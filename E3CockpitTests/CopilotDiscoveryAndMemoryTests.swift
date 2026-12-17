import SwiftData
import XCTest
@testable import E3Cockpit

private final class CopilotMockKeychain: KeychainBackend, @unchecked Sendable {
    func read(service: String, account: String) throws -> Data? { Data("test-key".utf8) }
    func write(_ data: Data, service: String, account: String) throws {}
    func delete(service: String, account: String) throws {}
}

private final class CopilotMockPlacesTransport: PlacesDiscoveryTransport, @unchecked Sendable {
    private let lock = NSLock()
    var requests: [URLRequest] = []
    func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        lock.withLock { requests.append(request) }
        let url = request.url!.absoluteString
        let res = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
        if url.contains("searchText") {
            let json = """
            {"places":[
              {"id":"visited-1","displayName":{"text":"Visited Cafe"},"location":{"latitude":30.620,"longitude":-96.338},"types":["cafe"]},
              {"id":"new-1","displayName":{"text":"New Bistro"},"location":{"latitude":30.621,"longitude":-96.339},"types":["restaurant"]}
            ]}
            """
            return (Data(json.utf8), res)
        }
        let ent = """
        {"id":"new-1","regularOpeningHours":{"openNow":true,"weekdayDescriptions":["Mon: 8-8"]},"rating":4.7,"userRatingCount":120,"priceLevel":"PRICE_LEVEL_MODERATE"}
        """
        return (Data(ent.utf8), res)
    }
}

final class CopilotDiscoveryAndMemoryTests: XCTestCase {
    @MainActor
    func testTieredDiscoveryExcludesVisitedAndCachesEnterprise() async throws {
        let container = try ModelContainer(
            for: TripRecord.self, ParkingSpot.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true)
        )
        let ctx = container.mainContext
        let visited = TripRecord(rideStartedAt: Date(), predicted: .unavailable(reason: "none"), actual: .unavailable(reason: "none"), visitedPlaceIDs: ["visited-1"])
        ctx.insert(visited)
        let rack = ParkingSpot(id: "tamu/bistro", source: .tamu, coordinate: GeoCoordinate(latitude: 30.6211, longitude: -96.3391), name: "Bistro Rack", buildingFavoriteKey: "eng")
        ctx.insert(rack)
        try ctx.save()

        let transport = CopilotMockPlacesTransport()
        let service = DestinationDiscoveryService(
            credentials: KeychainCredentialStore(backend: CopilotMockKeychain()),
            transport: transport, modelContext: ctx
        )
        let origin = GeoCoordinate(latitude: 30.6152, longitude: -96.3429)
        let first = try await service.discover(query: "dinner", origin: origin, chargePercent: .measured(85, at: Date()))
        XCTAssertEqual(first.map(\.placeID), ["new-1"])
        XCTAssertEqual(first.first?.isOpenNow, true)
        XCTAssertEqual(first.first?.fromCache, false)
        XCTAssertEqual(service.monthlyEnterpriseFetches, 1)

        // Second call uses cached Enterprise details (zero additional Enterprise fetches)
        let second = try await service.discover(query: "dinner", origin: origin, chargePercent: .measured(85, at: Date()))
        XCTAssertEqual(second.first?.fromCache, true)
        XCTAssertEqual(service.monthlyEnterpriseFetches, 1)

        // LocationMemoryEngine honors deletions
        let memory = LocationMemoryEngine(modelContext: ctx)
        visited.parkingSpotID = "tamu/bistro"
        try ctx.save()
        XCTAssertEqual(memory.search(query: "Where did I park for eng last time?").count, 1)
        ctx.delete(visited)
        try ctx.save()
        XCTAssertTrue(memory.search(query: "Where did I park for eng last time?").isEmpty)
    }
}
