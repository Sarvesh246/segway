import XCTest
@testable import E3Cockpit

final class CopilotDestinationsTests: XCTestCase {
    @MainActor func testStartRechecksBatteryAfterRecommendation() async throws {
        let ride = CockpitRide()
        let fixture = TripFixture()
        let provider = try fixture.connected(ride)
        let entry = try await provider.reply("food")
        ride.copilot.entries = [entry]
        XCTAssertEqual(entry.details?.dwell.value, 1800)
        XCTAssertTrue(ride.copilot.perform(.accept, entry: entry, ride: ride))
        let profile = IntelligenceProfile()
        profile.usableCapacityWh = .measured(150, at: .now)
        provider.context.insert(profile)
        ride.data.connected = true
        ride.data.telemetry.stateOfChargePercent = .measured(30, at: .now)
        ride.data.telemetry.rideMode = .measured(.drive, at: .now)
        ride.data.reserve = .measured(25, at: .now)
        XCTAssertFalse(ride.copilot.perform(.start, entry: entry, ride: ride))
        XCTAssertNotNil(ride.copilot.actionError)
        XCTAssertNil(ride.stop)
        withExtendedLifetime(provider) {}
    }
}
