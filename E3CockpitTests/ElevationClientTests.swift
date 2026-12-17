import XCTest
import Synchronization
@testable import E3Cockpit

private final class MemoryElevationStore: ElevationGridStoring, @unchecked Sendable {
    var saved: [ElevationCellKey: HeightSample] = [:]
    func load(revision: String) -> [ElevationCellKey: HeightSample] { saved }
    func save(_ cells: [ElevationCellKey: HeightSample], revision: String) { saved = cells }
}

private final class ElevationQuotaStore: QuotaPersisting, @unchecked Sendable {
    var data: Data?
    func load() -> Data? { data }
    func save(_ data: Data) { self.data = data }
}

final class ElevationClientTests: XCTestCase {
    func test150StationsBatchingWarmRestartAndNoGooglePersistence() async throws {
        let store = MemoryElevationStore()
        let openMeteoBatches = Mutex<[Int]>([])
        let gate = NavigationQuotaGate(
            budgets: [.googleElevation: GoogleServiceBudget(dailyCap: 10, monthlyCap: 100)],
            store: ElevationQuotaStore()
        ) { req in
            let url = try XCTUnwrap(req.url)
            if url.host == "maps.googleapis.com" {
                return NavigationHTTPResponse(data: Data(#"{"status":"OVER_QUERY_LIMIT","results":[]}"#.utf8), statusCode: 200, headers: [:])
            }
            let comps = URLComponents(url: url, resolvingAgainstBaseURL: false)
            let lats = comps?.queryItems?.first(where: { $0.name == "latitude" })?.value?.split(separator: ",") ?? []
            openMeteoBatches.withLock { $0.append(lats.count) }
            let values = Array(repeating: "102.5", count: lats.count).joined(separator: ",")
            return NavigationHTTPResponse(data: Data("{\"elevation\":[\(values)]}".utf8), statusCode: 200, headers: [:])
        }

        let start = GeoCoordinate(latitude: 30.6000, longitude: -96.3400)
        let end = GeoCoordinate(latitude: 30.7100, longitude: -96.3400) // ~12.2 km -> 150 stations
        let client = ElevationClient(googleAPIKey: "gkey", quotaGate: gate, store: store)
        let stations = try await client.profile(polyline: [start, end])

        XCTAssertEqual(stations.count, 150)
        XCTAssertEqual(openMeteoBatches.withLock { $0 }, [100, 50])
        XCTAssertFalse(store.saved.keys.contains(where: { $0.source == .google }))

        // Warm restart: new client with same store should make zero network calls
        let gate2 = NavigationQuotaGate(budgets: [:], store: ElevationQuotaStore()) { _ in
            XCTFail("Expected zero terrain calls on warm restart")
            return NavigationHTTPResponse(data: Data(), statusCode: 500, headers: [:])
        }
        let client2 = ElevationClient(googleAPIKey: "", quotaGate: gate2, store: store)
        let warmStations = try await client2.profile(polyline: [start, end])
        XCTAssertEqual(warmStations.count, 150)
        XCTAssertEqual(warmStations.first?.height.value?.source, .openMeteo)
    }

    func testGoogleHeightsAreTransient() async throws {
        let store = MemoryElevationStore()
        let gate = NavigationQuotaGate(
            budgets: [.googleElevation: GoogleServiceBudget(dailyCap: 10, monthlyCap: 100)],
            store: ElevationQuotaStore()
        ) { _ in
            let data = Data(#"""
            {"status":"OK","results":[{"elevation":95.0,"location":{"lat":30.6100,"lng":-96.3400}},
            {"elevation":98.0,"location":{"lat":30.6105,"lng":-96.3400}}]}
            """#.utf8)
            return NavigationHTTPResponse(data: data, statusCode: 200, headers: [:])
        }
        let client = ElevationClient(googleAPIKey: "gkey", quotaGate: gate, store: store)
        let stations = try await client.profile(polyline: [
            GeoCoordinate(latitude: 30.6100, longitude: -96.3400),
            GeoCoordinate(latitude: 30.6105, longitude: -96.3400)
        ])
        XCTAssertEqual(stations.first?.height.value?.source, .google)
        XCTAssertTrue(store.saved.isEmpty)
    }
}

