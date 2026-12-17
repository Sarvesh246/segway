import XCTest
@testable import E3Cockpit

final class RouteGuidanceTests: XCTestCase {
    @MainActor func testRackWalkReturnAndEnd() async throws {
        let fixture = TripFixture()
        let ride = CockpitRide()
        let provider = try fixture.connected(ride)
        let entry = try await provider.reply("food")
        ride.copilot.entries = [entry]
        XCTAssertTrue(ride.copilot.perform(.start, entry: entry, ride: ride))
        let rack = try XCTUnwrap(entry.details?.rack)
        fixture.update?(rack, .now, 0, 40)
        XCTAssertEqual(ride.stop?.walking, false)
        fixture.update?(rack, .now, 0, 5)
        XCTAssertEqual(ride.stop?.walking, true)
        ride.navigate?(.next)
        XCTAssertEqual(ride.stop?.destination, entry.details?.rackName)
        fixture.update?(rack, .now, 0, 5)
        XCTAssertEqual(ride.stop?.destination, "Return to start")
        XCTAssertFalse(ride.hasNext)
        fixture.failure?()
        XCTAssertNil(ride.stop?.leg.turn.value)
        ride.navigate?(.end)
        XCTAssertNil(fixture.update)
        XCTAssertNil(ride.stop)
        withExtendedLifetime(provider) {}
    }
}
