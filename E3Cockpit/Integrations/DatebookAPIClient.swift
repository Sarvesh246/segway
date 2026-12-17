import Foundation

enum DatebookItemKind: String, Codable, CaseIterable, Sendable {
    case event
    case classSession
    case appointment
    case task
    case deadline
    case recurringSeries

    var endpointPath: String {
        switch self {
        case .event: "events"
        case .classSession: "classes"
        case .appointment: "appointments"
        case .task: "tasks"
        case .deadline: "deadlines"
        case .recurringSeries: "series"
        }
    }
}

struct DatebookSeries: Codable, Equatable, Identifiable, Sendable {
    var id: String
    var title: String
    var recurrenceRule: String? = nil
    var occurrences: [DatebookEvent] = []
}

struct DatebookDeltaPage: Codable, Equatable, Sendable {
    var events: [DatebookEvent] = []
    var tasks: [DatebookTask] = []
    var series: [DatebookSeries] = []
    var deletedIDs: [String] = []
    var nextSyncToken: String? = nil
}

struct SmartLeaveByReminder: Codable, Equatable, Sendable {
    var eventID: String
    var leaveBy: Date
    var message: String
}

enum DatebookAPIError: Error, Equatable, Sendable {
    case missingToken
    case invalidBaseURL
    case writeBackDisabled
    case invalidResponse
    case httpStatus(Int)
}

protocol DatebookHTTPTransport: Sendable {
    func data(for request: URLRequest) async throws -> (Data, URLResponse)
}

struct URLSessionDatebookTransport: DatebookHTTPTransport {
    func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        try await URLSession.shared.data(for: request)
    }
}

actor DatebookAPIClient {
    private let baseURL: URL
    private let credentials: KeychainCredentialStore
    private let transport: any DatebookHTTPTransport
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder

    private(set) var isWriteBackEnabled: Bool

    init(
        baseURL: URL,
        credentials: KeychainCredentialStore = .shared,
        transport: any DatebookHTTPTransport = URLSessionDatebookTransport(),
        isWriteBackEnabled: Bool = false
    ) {
        self.baseURL = baseURL
        self.credentials = credentials
        self.transport = transport
        self.isWriteBackEnabled = isWriteBackEnabled

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        self.encoder = encoder

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        self.decoder = decoder
    }

    func setWriteBackEnabled(_ enabled: Bool) {
        isWriteBackEnabled = enabled
    }

    func fetchItems(
        kind: DatebookItemKind,
        since syncToken: String? = nil,
        from startDate: Date? = nil,
        to endDate: Date? = nil
    ) async throws -> DatebookDeltaPage {
        let request = try authorizedRequest(
            path: "v1/datebook/\(kind.endpointPath)",
            method: "GET",
            queryItems: syncQueryItems(syncToken: syncToken, from: startDate, to: endDate)
        )
        let data = try await execute(request)
        return try decoder.decode(DatebookDeltaPage.self, from: data)
    }

    func fetchAll(
        since syncToken: String? = nil,
        from startDate: Date? = nil,
        to endDate: Date? = nil
    ) async throws -> DatebookDeltaPage {
        let request = try authorizedRequest(
            path: "v1/datebook/sync",
            method: "GET",
            queryItems: syncQueryItems(syncToken: syncToken, from: startDate, to: endDate)
        )
        let data = try await execute(request)
        return try decoder.decode(DatebookDeltaPage.self, from: data)
    }

    func writeLeaveByReminder(_ reminder: SmartLeaveByReminder) async throws {
        guard isWriteBackEnabled else {
            throw DatebookAPIError.writeBackDisabled
        }
        var request = try authorizedRequest(
            path: "v1/datebook/reminders",
            method: "POST",
            queryItems: []
        )
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try encoder.encode(reminder)
        _ = try await execute(request)
    }

    private func authorizedRequest(
        path: String,
        method: String,
        queryItems: [URLQueryItem]
    ) throws -> URLRequest {
        guard let token = try credentials.string(for: .datebookToken)?
            .trimmingCharacters(in: .whitespacesAndNewlines),
              !token.isEmpty else {
            throw DatebookAPIError.missingToken
        }
        let endpoint = baseURL.appendingPathComponent(path)
        guard var components = URLComponents(url: endpoint, resolvingAgainstBaseURL: false) else {
            throw DatebookAPIError.invalidBaseURL
        }
        if !queryItems.isEmpty {
            components.queryItems = queryItems
        }
        guard let url = components.url else {
            throw DatebookAPIError.invalidBaseURL
        }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        return request
    }

    private func syncQueryItems(syncToken: String?, from: Date?, to: Date?) -> [URLQueryItem] {
        var items: [URLQueryItem] = []
        if let syncToken, !syncToken.isEmpty {
            items.append(URLQueryItem(name: "syncToken", value: syncToken))
        }
        let formatter = ISO8601DateFormatter()
        if let from {
            items.append(URLQueryItem(name: "from", value: formatter.string(from: from)))
        }
        if let to {
            items.append(URLQueryItem(name: "to", value: formatter.string(from: to)))
        }
        return items
    }

    private func execute(_ request: URLRequest) async throws -> Data {
        let (data, response) = try await transport.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw DatebookAPIError.invalidResponse
        }
        guard (200..<300).contains(http.statusCode) else {
            throw DatebookAPIError.httpStatus(http.statusCode)
        }
        return data
    }
}
