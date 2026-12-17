import SwiftData
import XCTest
@testable import E3Cockpit

final class EnergyPredictorTests: XCTestCase {
    func testRangeBandsFixtureAndInvalidInputs() throws {
        let now = Date()
        let bands = EnergyPredictor.rangeBands(
            charge: .measured(80, at: now),
            reserve: .estimated(15, confidence: 1, sampleCount: 0),
            capacity: .estimated(340, confidence: 0, sampleCount: 0),
            whPerMile: .estimated(15, confidence: 0, sampleCount: 0),
            mode: .measured(.drive, at: now)
        )
        let v = try XCTUnwrap(bands.value)
        XCTAssertEqual(v.realistic, 14.7333, accuracy: 0.01)
        XCTAssertEqual(v.conservative, 12.2777, accuracy: 0.01)
        XCTAssertEqual(v.optimistic, 18.4166, accuracy: 0.01)

        // 0% and below-floor yield 0 range
        let zero = EnergyPredictor.rangeBands(
            charge: .measured(10, at: now),
            reserve: .estimated(15, confidence: 1, sampleCount: 0),
            capacity: .estimated(340, confidence: 0, sampleCount: 0),
            whPerMile: .estimated(15, confidence: 0, sampleCount: 0),
            mode: .measured(.drive, at: now)
        )
        XCTAssertEqual(zero.value?.realistic, 0)

        // Stale preserves oldest timestamp
        let older = now.addingTimeInterval(-600)
        let newer = now.addingTimeInterval(-120)
        let stale = EnergyPredictor.rangeBands(
            charge: .stale(80, lastMeasured: newer),
            reserve: .estimated(15, confidence: 1, sampleCount: 0),
            capacity: .stale(340, lastMeasured: older),
            whPerMile: .estimated(15, confidence: 0, sampleCount: 0),
            mode: .measured(.drive, at: now)
        )
        XCTAssertEqual(stale.provenance, .stale(lastMeasured: older))

        // Invalid / missing mode / nonpositive / NaN
        XCTAssertNil(EnergyPredictor.rangeBands(
            charge: .measured(80, at: now),
            reserve: .estimated(15, confidence: 1, sampleCount: 0),
            capacity: .estimated(340, confidence: 0, sampleCount: 0),
            whPerMile: .estimated(15, confidence: 0, sampleCount: 0),
            mode: .unavailable(reason: "Missing")
        ).value)
        XCTAssertNil(EnergyPredictor.rangeBands(
            charge: .measured(105, at: now),
            reserve: .estimated(15, confidence: 1, sampleCount: 0),
            capacity: .estimated(340, confidence: 0, sampleCount: 0),
            whPerMile: .estimated(0, confidence: 0, sampleCount: 0),
            mode: .measured(.drive, at: now)
        ).value)
    }

    func testTripEngineFiveMileAndTenMileRoundTripFixture() throws {
        let battery = TripEngine.Battery(
            charge: .measured(80, at: .now),
            mode: .measured(.drive, at: .now),
            capacity: .estimated(340, confidence: 0, sampleCount: 0),
            rates: EnergyBaselines(),
            reserve: .estimated(15, confidence: 1, sampleCount: 0)
        )
        XCTAssertEqual(try XCTUnwrap(battery.energy(5).value), 75, accuracy: 0.01)
        XCTAssertEqual(try XCTUnwrap(battery.remaining(5).value), 57.941, accuracy: 0.01)
        XCTAssertEqual(try XCTUnwrap(battery.remaining(10).value), 35.882, accuracy: 0.01)
    }

    @MainActor
    func testProviderPreviewAndCopilotAgreement() async throws {
        let container = try ModelContainer(
            for: IntelligenceProfile.self, TripRecord.self, ParkingSpot.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true)
        )
        let context = ModelContext(container)
        let ride = CockpitRide()
        ride.data.connected = true
        ride.data.reserve = .estimated(15, confidence: 0, sampleCount: 0)
        ride.data.telemetry.isScooterAwake = .measured(true, at: .now)
        ride.data.telemetry.stateOfChargePercent = .measured(80, at: .now)
        ride.data.telemetry.rideMode = .measured(.drive, at: .now)
        ride.refreshLiveRange()

        let handlers = CopilotToolHandlers(ride: ride, modelContext: context)
        let toolRange = handlers.getPersonalizedRange(PersonalizedRangeArgs(mode: nil, reserve_pct: 15))
        XCTAssertEqual(try XCTUnwrap(ride.data.range.value?.realistic), try XCTUnwrap(toolRange.realisticMiles.value), accuracy: 0.01)
        XCTAssertEqual(try XCTUnwrap(toolRange.conservativeMiles.value), 12.277, accuracy: 0.01)
        XCTAssertEqual(try XCTUnwrap(toolRange.optimisticMiles.value), 18.416, accuracy: 0.01)

        let provider = CopilotProvider(ride: ride, context: context)
        let reply = try await provider.reply("How far can I go?")
        XCTAssertTrue(reply.message.text.contains("14.7 mi"))
    }
}
