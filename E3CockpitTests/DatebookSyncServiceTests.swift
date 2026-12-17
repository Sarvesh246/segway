import SwiftData
import XCTest
@testable import E3Cockpit

private final class SyncMockKeychain: KeychainBackend, @unchecked Sendable {
    func read(service: String, account: String) throws -> Data? { Data("tok".utf8) }
    func write(_ data: Data, service: String, account: String) throws {}
    func delete(service: String, account: String) throws {}
}

private final class SyncMockTransport: DatebookHTTPTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var _payload: Data = Data()
    var payload: Data {
        get { lock.withLock { _payload } }
        set { lock.withLock { _payload = newValue } }
    }

    func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
        return (payload, response)
    }
}

final class DatebookSyncServiceTests: XCTestCase {
    @MainActor
    func testDeltaSyncTriggersOneTimeVenueBindingPromptAndReusesOnRecurrences() async throws {
        let container = try ModelContainer(
            for: VenueBinding.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true)
        )
        let store = KeychainCredentialStore(backend: SyncMockKeychain())
        let transport = SyncMockTransport()
        let client = DatebookAPIClient(
            baseURL: URL(string: "https://datebook.example.com")!,
            credentials: store,
            transport: transport
        )
        let service = DatebookSyncService(client: client, modelContext: container.mainContext)

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let t0 = Date(timeIntervalSince1970: 1_760_000_000)
        let occ1 = DatebookEvent(
            id: "lab-1", title: "ENG 216 Lab",
            start: .measured(t0, at: t0),
            end: .measured(t0.addingTimeInterval(3_600), at: t0),
            room: "ENG 216 Lab"
        )
        let occ2 = DatebookEvent(
            id: "lab-2", title: "ENG 216 Lab",
            start: .measured(t0.addingTimeInterval(604_800), at: t0),
            end: .measured(t0.addingTimeInterval(608_400), at: t0),
            room: "ENG 216 Lab"
        )
        let page1 = DatebookDeltaPage(
            series: [DatebookSeries(id: "ser-1", title: "ENG 216 Lab", occurrences: [occ1, occ2])],
            nextSyncToken: "delta-1"
        )
        transport.payload = try encoder.encode(page1)

        let firstResult = try await service.syncForeground(now: t0)
        XCTAssertEqual(firstResult.syncToken, "delta-1")
        XCTAssertEqual(firstResult.resolvedEvents.count, 2)
        XCTAssertTrue(firstResult.resolvedEvents.allSatisfy(\.needsVenueBinding))
        // One-time prompt deduplicated across both occurrences of "ENG 216 Lab"
        XCTAssertEqual(firstResult.pendingVenuePrompts.count, 1)
        let prompt = try XCTUnwrap(firstResult.pendingVenuePrompts.first)
        XCTAssertEqual(prompt.suggestedMatchField, .room)
        XCTAssertEqual(prompt.suggestedMatchText, "ENG 216 Lab")

        // User binds building coordinate + preferred rack once
        let coord = GeoCoordinate(latitude: 30.621, longitude: -96.340)
        _ = try service.saveVenueBinding(for: prompt, coordinate: coord, preferredRackID: "tamu/6750")
        XCTAssertTrue(service.pendingVenuePrompts.isEmpty)
        XCTAssertTrue(service.resolvedEvents.allSatisfy { !$0.needsVenueBinding && $0.preferredRackID == "tamu/6750" })

        // Future recurrence syncs automatically resolve without prompting
        let occ3 = DatebookEvent(
            id: "lab-3", title: "ENG 216 Lab",
            start: .measured(t0.addingTimeInterval(1_209_600), at: t0),
            end: .measured(t0.addingTimeInterval(1_213_200), at: t0),
            room: "  eng  216  lab "
        )
        transport.payload = try encoder.encode(DatebookDeltaPage(events: [occ3], nextSyncToken: "delta-2"))
        let secondResult = try await service.syncForeground(now: t0.addingTimeInterval(600))
        XCTAssertEqual(secondResult.syncToken, "delta-2")
        XCTAssertTrue(secondResult.pendingVenuePrompts.isEmpty)
        let resolved3 = try XCTUnwrap(secondResult.resolvedEvents.first { $0.id == "lab-3" })
        XCTAssertFalse(resolved3.needsVenueBinding)
        XCTAssertEqual(resolved3.coordinate, coord)
        XCTAssertEqual(resolved3.preferredRackID, "tamu/6750")
    }
}
