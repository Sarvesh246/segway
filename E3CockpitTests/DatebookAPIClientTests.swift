import XCTest
@testable import E3Cockpit

private final class MockKeychainBackend: KeychainBackend, @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [String: Data] = [:]

    func read(service: String, account: String) throws -> Data? {
        lock.withLock { storage["\(service):\(account)"] }
    }

    func write(_ data: Data, service: String, account: String) throws {
        lock.withLock { storage["\(service):\(account)"] = data }
    }

    func delete(service: String, account: String) throws {
        lock.withLock { _ = storage.removeValue(forKey: "\(service):\(account)") }
    }
}

private final class MockDatebookTransport: DatebookHTTPTransport, @unchecked Sendable {
    private let lock = NSLock()
    var recordedRequests: [URLRequest] = []
    var responseData: Data = Data()
    var statusCode: Int = 200

    func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        lock.withLock { recordedRequests.append(request) }
        let response = HTTPURLResponse(
            url: request.url!,
            statusCode: statusCode,
            httpVersion: nil,
            headerFields: nil
        )!
        return (responseData, response)
    }
}

final class DatebookAPIClientTests: XCTestCase {
    func testReadOnlyFetchAndWriteBackGate() async throws {
        let store = KeychainCredentialStore(backend: MockKeychainBackend())
        let transport = MockDatebookTransport()
        let baseURL = URL(string: "https://datebook.example.com")!
        let client = DatebookAPIClient(baseURL: baseURL, credentials: store, transport: transport)

        // Missing token fails before network call
        do {
            _ = try await client.fetchAll()
            XCTFail("Expected missingToken error")
        } catch let error as DatebookAPIError {
            XCTAssertEqual(error, .missingToken)
        }

        try store.setString("secret-token-123", for: .datebookToken)

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let page = DatebookDeltaPage(
            events: [DatebookEvent(
                id: "ev-1", title: "CSCE 315",
                start: .measured(Date(), at: Date()),
                end: .measured(Date().addingTimeInterval(3_600), at: Date()),
                room: "ENG 216 Lab"
            )],
            tasks: [DatebookTask(id: "tk-1", title: "Submit lab")],
            nextSyncToken: "tok-2"
        )
        transport.responseData = try encoder.encode(page)

        let fetched = try await client.fetchItems(kind: .classSession, since: "tok-1")
        XCTAssertEqual(fetched.events.count, 1)
        XCTAssertEqual(transport.recordedRequests.last?.value(forHTTPHeaderField: "Authorization"), "Bearer secret-token-123")
        XCTAssertTrue(transport.recordedRequests.last?.url?.absoluteString.contains("v1/datebook/classes") == true)

        // Write-back is gated off by default
        let reminder = SmartLeaveByReminder(eventID: "ev-1", leaveBy: Date(), message: "Leave now")
        do {
            try await client.writeLeaveByReminder(reminder)
            XCTFail("Expected writeBackDisabled error")
        } catch let error as DatebookAPIError {
            XCTAssertEqual(error, .writeBackDisabled)
        }

        await client.setWriteBackEnabled(true)
        transport.responseData = Data("{}".utf8)
        try await client.writeLeaveByReminder(reminder)
        XCTAssertEqual(transport.recordedRequests.last?.httpMethod, "POST")
        XCTAssertTrue(transport.recordedRequests.last?.url?.absoluteString.contains("v1/datebook/reminders") == true)
    }
}
