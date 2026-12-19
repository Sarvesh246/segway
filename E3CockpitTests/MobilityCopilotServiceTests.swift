import SwiftData
import XCTest
@testable import E3Cockpit

private final class GeminiMockKeychain: KeychainBackend, @unchecked Sendable {
    func read(service: String, account: String) throws -> Data? { Data("gemini-key".utf8) }
    func write(_ data: Data, service: String, account: String) throws {}
    func delete(service: String, account: String) throws {}
}

private final class GeminiMockTransport: GeminiHTTPTransport, @unchecked Sendable {
    private let lock = NSLock()
    var turn = 0
    func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        let current = lock.withLock { defer { turn += 1 }; return turn }
        let res = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
        if current == 0 {
            let call = """
            {"candidates":[{"content":{"role":"model","parts":[{"functionCall":{"name":"get_scooter_status","args":{}}}]}}]}
            """
            return (Data(call.utf8), res)
        }
        let reply = """
        {"candidates":[{"content":{"role":"model","parts":[{"text":"Your scooter is at 82% SoC (Live)."}]}}]}
        """
        return (Data(reply.utf8), res)
    }
}

final class MobilityCopilotServiceTests: XCTestCase {
    @MainActor
    func testMultiTurnToolLoopFeedbackAndExplanationBuilder() async throws {
        let container = try ModelContainer(
            for: IntelligenceProfile.self, TripTemplate.self, TripRecord.self, ParkingSpot.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true)
        )
        let profile = IntelligenceProfile()
        container.mainContext.insert(profile)
        try container.mainContext.save()

        let ride = CockpitRide()
        ride.data.connected = true
        ride.data.telemetry.stateOfChargePercent = .measured(82, at: Date())
        let handlers = CopilotToolHandlers(ride: ride, modelContext: container.mainContext)
        let service = MobilityCopilotService(
            credentials: KeychainCredentialStore(backend: GeminiMockKeychain()),
            transport: GeminiMockTransport(),
            handlers: handlers,
            modelContext: container.mainContext
        )

        let entry = try await service.ask("What is my battery?", ride: ride)
        XCTAssertTrue(entry.message.text.contains("82%"))
        XCTAssertEqual(entry.scooterSource, ride.data.telemetry.stateOfChargePercent.provenance)

        let explainer = ExplanationBuilder()
        explainer.record(RecommendationTrace(
            recommendationID: "rec-1", category: .rack, summary: "Closest favorite rack.",
            segmentHistoryFactor: nil, whDeltaFactor: nil, elevationGainFactor: nil,
            rushBucketFactor: nil, adaptiveReserveFactor: nil, rackWalkFactor: "45s walk + 30s lock",
            confidenceBandFactor: "0.80"
        ))
        let exp = try XCTUnwrap(explainer.explain(recommendationID: "rec-1", question: "Why this rack?"))
        XCTAssertTrue(exp.rationale.contains("45s walk"))
    }

    @MainActor
    func testDefaultModelAndHTTPErrorParsing() async throws {
        XCTAssertEqual(MobilityCopilotService.defaultModelID, "gemini-3.5-flash-lite")

        let container = try ModelContainer(
            for: IntelligenceProfile.self, TripTemplate.self, TripRecord.self, ParkingSpot.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true)
        )
        let ride = CockpitRide()
        let handlers = CopilotToolHandlers(ride: ride, modelContext: container.mainContext)
        let failing = GeminiErrorMockTransport(
            statusCode: 404,
            body: #"{"error":{"code":404,"message":"Model not found for key."}}"#
        )
        let service = MobilityCopilotService(
            credentials: KeychainCredentialStore(backend: GeminiMockKeychain()),
            transport: failing,
            handlers: handlers,
            modelContext: container.mainContext
        )

        do {
            _ = try await service.ask("Hello?", ride: ride)
            XCTFail("Expected MobilityCopilotError.httpStatus")
        } catch let error as MobilityCopilotError {
            XCTAssertEqual(error, .httpStatus(404, message: "Model not found for key."))
            XCTAssertEqual(error.localizedDescription, "HTTP 404: Model not found for key.")
        }
    }
}

private final class GeminiSlowTransport: GeminiHTTPTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var seen: [URL] = []
    var requests: [URL] { lock.withLock { seen } }

    func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        lock.withLock { if let url = request.url { seen.append(url) } }
        throw URLError(.timedOut)
    }
}

extension MobilityCopilotServiceTests {
    /// A timeout must end the wait at once, on the model that is known to work.
    @MainActor
    func testTimeoutIsNotRetriedAndUsesTheDefaultModel() async throws {
        let transport = GeminiSlowTransport()
        let service = MobilityCopilotService(
            credentials: KeychainCredentialStore(backend: GeminiMockKeychain()),
            transport: transport, handlers: CopilotToolHandlers(ride: CockpitRide()))
        do {
            _ = try await service.ask("How far can I go?", ride: CockpitRide())
            XCTFail("Expected a timeout")
        } catch {
            XCTAssertEqual((error as? URLError)?.code, .timedOut)
        }
        XCTAssertEqual(transport.requests.count, 1)
        XCTAssertTrue(transport.requests.first?.absoluteString.contains(MobilityCopilotService.defaultModelID) == true)
    }
}

private struct GeminiErrorMockTransport: GeminiHTTPTransport {
    let statusCode: Int
    let body: String

    func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        let res = HTTPURLResponse(url: request.url!, statusCode: statusCode, httpVersion: nil, headerFields: nil)!
        return (Data(body.utf8), res)
    }
}
