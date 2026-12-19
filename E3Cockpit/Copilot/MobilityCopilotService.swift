import Foundation
import SwiftData

protocol GeminiHTTPTransport: Sendable {
    func data(for request: URLRequest) async throws -> (Data, URLResponse)
}

struct URLSessionGeminiTransport: GeminiHTTPTransport {
    /// A hard ceiling per request; the request's own timeout only measures silence.
    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.default
        configuration.timeoutIntervalForResource = 25
        return URLSession(configuration: configuration)
    }()

    func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        try await Self.session.data(for: request)
    }
}

enum MobilityCopilotError: Error, Equatable, Sendable, LocalizedError {
    case missingAPIKey
    case invalidEndpoint
    case httpStatus(Int, message: String? = nil)
    case maxIterationsExceeded

    var errorDescription: String? {
        switch self {
        case .missingAPIKey:
            return "Missing Gemini API key."
        case .invalidEndpoint:
            return "Invalid Gemini endpoint."
        case .httpStatus(let code, let message):
            let trimmed = message?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if !trimmed.isEmpty {
                return "HTTP \(code): \(trimmed)"
            }
            return code == 0 ? "Invalid HTTP response." : "HTTP \(code)."
        case .maxIterationsExceeded:
            return "Gemini returned no text response."
        }
    }
}

@MainActor
final class MobilityCopilotService {
    static let maxToolIterations = 8
    static let requestTimeout: TimeInterval = 20
    /// The whole answer, tool rounds included. Past this the phone answers instead.
    static let replyBudget: Duration = .seconds(35)
    static let defaultModelID = "gemini-3.5-flash-lite"

    private let credentials: KeychainCredentialStore
    private let transport: any GeminiHTTPTransport
    private let registry: CopilotToolRegistry
    let handlers: CopilotToolHandlers
    private let modelContext: ModelContext?
    private let decisionModel = DecisionAndReserveModel()
    var modelID: String
    /// Recent turns as plain text, so follow-up questions keep their context.
    private var history: [[String: Any]] = []
    private var conversation = 0
    private static let historyLimit = 12

    var hasKey: Bool {
        let key = (try? credentials.string(for: .geminiAPIKey))?.trimmingCharacters(in: .whitespacesAndNewlines)
        return key?.isEmpty == false
    }

    init(
        credentials: KeychainCredentialStore = .shared,
        transport: any GeminiHTTPTransport = URLSessionGeminiTransport(),
        handlers: CopilotToolHandlers,
        modelContext: ModelContext? = nil,
        modelID: String? = nil
    ) {
        self.credentials = credentials
        self.transport = transport
        self.handlers = handlers
        self.registry = CopilotToolRegistry(handlers: handlers)
        self.modelContext = modelContext
        self.modelID = modelID ?? Self.defaultModelID
    }

    /// Starts a new chat with no memory of the previous one.
    func reset() {
        conversation += 1
        history = []
        handlers.readOutsideText = false
    }

    /// Keeps on-phone actions in the conversation, so follow-ups still make sense.
    func remember(_ query: String, reply: String) {
        let turn: [[String: Any]] = [["role": "user", "parts": [["text": query]]],
                                     ["role": "model", "parts": [["text": reply]]]]
        history = Array((history + turn).suffix(Self.historyLimit))
    }

    private func endpoint(_ model: String) throws -> URL {
        let base = "https://generativelanguage.googleapis.com/v1beta/models/"
        guard let url = URL(string: base + model + ":generateContent") else {
            throw MobilityCopilotError.invalidEndpoint
        }
        return url
    }

    /// One quick retry covers the rate limits and hiccups that otherwise end a chat.
    private func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        for attempt in 0...1 {
            do {
                let (data, response) = try await transport.data(for: request)
                guard let http = response as? HTTPURLResponse else { throw MobilityCopilotError.httpStatus(0) }
                if attempt == 0, [429, 500, 502, 503].contains(http.statusCode) {
                    try await Task.sleep(for: .milliseconds(700))
                    continue
                }
                return (data, http)
            } catch let error as URLError where attempt == 0 && error.code != .cancelled && error.code != .timedOut {
                try await Task.sleep(for: .milliseconds(700))
            }
        }
        throw MobilityCopilotError.httpStatus(0)
    }

    func attach(to session: CopilotSession, ride: CockpitRide) {
        session.respond = { [weak self, weak ride] query in
            guard let self, let ride else { throw MobilityCopilotError.invalidEndpoint }
            return try await self.ask(query, ride: ride)
        }
        session.onAccept = { [weak self] card in
            self?.recordFeedback(accepted: true, card: card)
        }
        session.onDecline = { [weak self] card in
            self?.recordFeedback(accepted: false, card: card)
        }
    }

    func ask(_ query: String, ride: CockpitRide) async throws -> CopilotEntry {
        guard let apiKey = try credentials.string(for: .geminiAPIKey)?
            .trimmingCharacters(in: .whitespacesAndNewlines), !apiKey.isEmpty else {
            throw MobilityCopilotError.missingAPIKey
        }
        let declarationsObj = try JSONSerialization.jsonObject(with: try registry.declarationsJSONData())
        // A card proposed for an earlier question must not attach to this answer.
        handlers.beginTurn(query: query)
        let startedIn = conversation
        let instruction = Self.systemInstruction + "\n\n" + ScooterKnowledge.guide + "\n\nCurrent state:\n" + (await handlers.contextSummary())
        let question: [String: Any] = ["role": "user", "parts": [["text": query]]]
        var contents = history + [question]
        var finalText: String?

        let deadline = ContinuousClock.now + Self.replyBudget
        var interrupted = false
        for round in 0..<Self.maxToolIterations {
            if round > 0, ContinuousClock.now >= deadline { break }
            let body: [String: Any] = [
                "systemInstruction": ["parts": [["text": instruction]]],
                "contents": contents,
                "tools": [["functionDeclarations": declarationsObj]]
            ]
            var req = URLRequest(url: try endpoint(modelID), timeoutInterval: Self.requestTimeout)
            req.httpMethod = "POST"
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.setValue(apiKey, forHTTPHeaderField: "x-goog-api-key")
            if let bundleID = Bundle.main.bundleIdentifier, !bundleID.isEmpty {
                req.setValue(bundleID, forHTTPHeaderField: "X-Ios-Bundle-Identifier")
            }
            req.httpBody = try JSONSerialization.data(withJSONObject: body)

            let data: Data
            do {
                let (body, http) = try await send(req)
                guard (200..<300).contains(http.statusCode) else {
                    let errJSON = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any]
                    let errMsg = (errJSON?["error"] as? [String: Any])?["message"] as? String
                    throw MobilityCopilotError.httpStatus(http.statusCode, message: errMsg)
                }
                data = body
            } catch {
                // Something may already have happened; show it rather than losing it.
                guard !handlers.cards.isEmpty else { throw error }
                interrupted = true
                break
            }

            let json = (try JSONSerialization.jsonObject(with: data)) as? [String: Any]
            let candidates = json?["candidates"] as? [[String: Any]] ?? []
            let content = candidates.first?["content"] as? [String: Any]
            let parts = content?["parts"] as? [[String: Any]] ?? []
            if let content { contents.append(content) }

            let calls = parts.compactMap { $0["functionCall"] as? [String: Any] }
            if calls.isEmpty {
                finalText = parts.compactMap { $0["text"] as? String }.joined(separator: "\n")
                break
            }

            var responseParts: [[String: Any]] = []
            for call in calls {
                let name = call["name"] as? String ?? ""
                let argsDict = call["args"] as? [String: Any] ?? [:]
                let argsData = try JSONSerialization.data(withJSONObject: argsDict)
                let resultData = await registry.execute(toolName: name, argumentsJSON: argsData)
                let resultObj = (try? JSONSerialization.jsonObject(with: resultData)) ?? [:]
                var functionResponse: [String: Any] = ["name": name, "response": resultObj]
                if let callID = call["id"] as? String { functionResponse["id"] = callID }
                responseParts.append(["functionResponse": functionResponse])
            }
            contents.append(["role": "user", "parts": responseParts])
        }

        var text = finalText ?? ""
        if text.isEmpty {
            guard !handlers.cards.isEmpty else { throw MobilityCopilotError.maxIterationsExceeded }
            text = interrupted ? "I lost the connection while writing, but here’s what happened." : "Here you go."
        }

        let parsed = CopilotReplyParser.split(text)
        text = parsed.text.isEmpty ? "Here you go." : parsed.text
        if startedIn == conversation {
            history = Array((history + [question, ["role": "model", "parts": [["text": text + handlers.cards.memoryNote]]]]).suffix(Self.historyLimit))
        }

        let scooterSource = ride.data.telemetry.stateOfChargePercent.displayed(connected: ride.data.connected).provenance
        let wantsWake = handlers.wantsWake
        var entry = CopilotEntry(
            message: CopilotMessage(
                role: .assistant,
                text: text,
                createdAt: .now,
                itinerary: handlers.lastProposedItinerary
            ),
            scooterSource: scooterSource,
            contextSource: handlers.lastProposedItinerary?.plan.departure.provenance
        )
        entry.cards = handlers.cards
        entry.followUps = parsed.next
        entry.topic = handlers.topics.first ?? "ask:" + CopilotCommandParser.normalize(query)
        if wantsWake && ride.canOfferWake {
            entry.action = .wakeScooter
            entry.followUp = query
        } else if handlers.locationProblem != nil && (handlers.location as? TripLocation)?.isDenied == true {
            entry.action = .openLocationSettings
        }
        return entry
    }

    func recordFeedback(accepted: Bool, card: ProposedItineraryCard) {
        guard let modelContext,
              let profile = (try? modelContext.fetch(FetchDescriptor<IntelligenceProfile>()))?.first else { return }
        let chosen = accepted
            ? TripTradeOffWeights(travelTime: 0.40, energy: 0.30, walking: 0.15, preferredSegments: 0.15)
            : TripTradeOffWeights(travelTime: 0.20, energy: 0.40, walking: 0.25, preferredSegments: 0.15)
        var weights = profile.resolvedWeights
        decisionModel.updateTradeOffWeights(chosen: chosen, alternatives: [], current: &weights)
        profile.tradeOffWeights = weights
        try? modelContext.save()
    }
}
