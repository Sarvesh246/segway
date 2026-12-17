import XCTest
@testable import E3Cockpit

@MainActor
final class DetourEngineTests: XCTestCase {
    private typealias F = Phase5Fixture

    private struct StubPlaces: DetourPlacesProviding {
        let places: [DetourPlace]
        func search(query: DetourQuery, near center: GeoCoordinate) async throws -> [DetourPlace] { places }
    }

    func testComputesTimeAndEnergySlack() async throws {
        let stop = F.stop("Class", due: 1_200)
        let costs = F(path: { _, stop, _ in F.access(stop, ride: 600, walk: 0, back: 0, wh: 25) })
        let frame = F.frame([stop], rules: [stop.id: F.rule(stop)], costs: costs, charge: 50, reserve: 10)
        let slack = try await DetourEngine(places: StubPlaces(places: [])).slack(for: frame)
        XCTAssertEqual(slack.timeSeconds.value ?? -1, 600, accuracy: 0.1)
        // capacity 100 Wh * (50 - 10)% = 40 Wh above reserve; used 25 Wh => 15 Wh slack.
        XCTAssertEqual(slack.energyWh.value ?? -1, 15, accuracy: 0.1)
    }

    func testFiltersByCategoryAndSlackAndRecalculatesItinerary() async throws {
        let classStop = F.stop("Class", due: 1_500)
        let costs = F(path: { _, stop, _ in
            switch stop.title {
            case "Quick Cafe": F.access(stop, ride: 120, walk: 0, back: 0, wh: 5)
            case "Far Cafe": F.access(stop, ride: 1_200, walk: 0, back: 0, wh: 30)
            case "Hardware": F.access(stop, ride: 60, walk: 0, back: 0, wh: 2)
            default: F.access(stop, ride: 600, walk: 0, back: 0, wh: 20)
            }
        })
        let frame = F.frame([classStop], rules: [classStop.id: F.rule(classStop)],
                            costs: costs, charge: 50, reserve: 10)
        let places = [
            DetourPlace(id: "p1", name: "Quick Cafe",
                        coordinate: GeoCoordinate(latitude: 30.616, longitude: -96.341),
                        types: ["coffee_shop"]),
            DetourPlace(id: "p2", name: "Far Cafe",
                        coordinate: GeoCoordinate(latitude: 30.625, longitude: -96.330),
                        types: ["cafe"]),
            DetourPlace(id: "p3", name: "Hardware",
                        coordinate: GeoCoordinate(latitude: 30.615, longitude: -96.342),
                        types: ["hardware_store"])
        ]
        let engine = DetourEngine(places: StubPlaces(places: places))
        let candidates = try await engine.findDetours(in: frame, query: DetourQuery(category: .coffee, dwellDuration: 180))
        XCTAssertEqual(candidates.map(\.stop.title), ["Quick Cafe"])
        XCTAssertEqual(candidates.first?.proposedPlan.visits.count, 2)
        XCTAssertEqual(candidates.first?.feasibility.status, .feasible)
        XCTAssertEqual(candidates.first?.addedEnergyWh.value ?? -1, 5, accuracy: 0.1)
    }

    func testGoogleDetourPlacesClientUsesEssentialsProFieldMask() async throws {
        final class MaskBox: @unchecked Sendable {
            private let lock = NSLock()
            private var _value: String?
            var value: String? {
                get { lock.withLock { _value } }
                set { lock.withLock { _value = newValue } }
            }
        }
        let capturedMask = MaskBox()
        let payload = """
        {"places":[{"id":"abc","displayName":{"text":"Quad Coffee"},"location":{"latitude":30.615,"longitude":-96.342},"types":["coffee_shop"]}]}
        """.data(using: .utf8)!
        let client = GoogleDetourPlacesClient(key: "test-key") { request in
            capturedMask.value = request.value(forHTTPHeaderField: "X-Goog-FieldMask")
            return NavigationHTTPResponse(data: payload, statusCode: 200, headers: [:])
        }
        let found = try await client.search(query: DetourQuery(category: .coffee),
                                            near: GeoCoordinate(latitude: 30.615, longitude: -96.342))
        XCTAssertEqual(capturedMask.value, "places.id,places.displayName,places.location,places.types")
        XCTAssertEqual(found.first?.name, "Quad Coffee")
        XCTAssertEqual(found.first?.types, ["coffee_shop"])
    }
}
