import XCTest
@testable import E3Cockpit

@MainActor
final class UsageDayTests: XCTestCase {
    private func sample(_ mph: Double, charge: Double) -> ScooterTelemetry {
        var t = ScooterTelemetry.unavailable(reason: "Scenario")
        t.speedMPH = .measured(mph, at: .now)
        t.stateOfChargePercent = .measured(charge, at: .now)
        t.isScooterAwake = .measured(true, at: .now)
        t.rideMode = .measured(.drive, at: .now)
        return t
    }

    func testNormalDayCommuteStoplightAndReturn() {
        let state = AppState()
        for charge in [95.0, 67.0] {
            state.applyLiveTelemetry(sample(0, charge: charge))
            XCTAssertFalse(state.isWriteLocked)
            state.handle(.open(.planner))
            XCTAssertTrue(state.isPlannerPresented)
            state.applyLiveTelemetry(sample(12, charge: charge))
            XCTAssertFalse(state.isPlannerPresented)
            XCTAssertTrue(state.ride.autoActivate)
            state.dismissCockpit()
            state.applyLiveTelemetry(sample(0, charge: charge - 5))
            XCTAssertEqual(state.routeMode, .cockpit)
            state.applyLiveTelemetry(sample(10, charge: charge - 6))
            state.applyLiveTelemetry(sample(0, charge: charge - 10))
            state.dismissCockpit()
            XCTAssertEqual(state.routeMode, .parked)
            state.handleBLEDisconnected()
            XCTAssertTrue(state.ride.data.telemetry.stateOfChargePercent.provenance.isStale)
            XCTAssertNil(state.ride.data.range.value)
        }
    }

    func testSometimesDayPhoneOnlyPlanningAndInterruptedSetup() {
        let state = AppState()
        state.handle(.open(.settings))
        state.handleScenePhase(.background)
        XCTAssertEqual(state.activeDrawer, .settings)
        state.activeDrawer = nil
        state.handle(.open(.planner))
        XCTAssertTrue(state.isPlannerPresented)
        XCTAssertTrue(state.isWriteLocked)
        let home = GeoCoordinate(latitude: 30.6, longitude: -96.3)
        let shop = StopNode(title: "Shop", coordinate: .init(latitude: 30.61, longitude: -96.31))
        let roundTrip = DestinationSearch.stops([shop], from: home, returning: true)
        XCTAssertEqual(DestinationSearch.stops(roundTrip, from: home, returning: true).count, 2)
        state.isPlannerPresented = false
        state.applyLiveTelemetry(sample(0, charge: 41))
        state.handleBLEDisconnected(reason: "Out of range")
        state.markBLEConnected()
        XCTAssertTrue(state.isWriteLocked)
        XCTAssertNil(state.ride.data.telemetry.stateOfChargePercent.live)
        state.applyLiveTelemetry(sample(0, charge: 38))
        XCTAssertFalse(state.isWriteLocked)
        XCTAssertNil(state.lastBLEError)
    }

    func testEdgeDayCrawlLostSpeedAndLowBattery() {
        let state = AppState()
        state.applyLiveTelemetry(sample(0, charge: 8))
        state.handle(.copilot)
        XCTAssertTrue(state.isCopilotPresented)
        for speed in [0.01, 0.79, 2.0] {
            state.applyLiveTelemetry(sample(speed, charge: 7))
            XCTAssertFalse(state.isCopilotPresented)
            XCTAssertFalse(state.ride.autoActivate)
            XCTAssertTrue(state.isWriteLocked)
            state.handle(.open(.controls))
            XCTAssertNil(state.activeDrawer)
        }
        let lastCharge = state.ride.data.telemetry.stateOfChargePercent
        let expired = lastCharge.expiring(after: 15, now: Date().addingTimeInterval(16))
        XCTAssertTrue(expired.provenance.isStale)
        XCTAssertNil(expired.live)
        var interrupted = sample(0, charge: 6)
        interrupted.speedMPH = .unavailable(reason: "Missed poll")
        state.applyLiveTelemetry(interrupted)
        XCTAssertTrue(state.ride.data.moving)
        interrupted.speedMPH = .stale(0, lastMeasured: .distantPast)
        state.applyLiveTelemetry(interrupted)
        XCTAssertTrue(state.isWriteLocked)
        XCTAssertEqual(state.routeMode, .cockpit)
        state.applyLiveTelemetry(sample(0, charge: 5))
        XCTAssertEqual(state.routeMode, .parked)
        XCTAssertFalse(state.isWriteLocked)
    }
}
