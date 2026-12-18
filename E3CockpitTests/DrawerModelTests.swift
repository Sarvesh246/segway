import Foundation
import XCTest
@testable import E3Cockpit

final class DrawerModelTests: XCTestCase {
    func testSagNeedsRecentIdleAndMeasuredDraw() {
        var log = BatteryLog()
        var t = ScooterTelemetry.unavailable(reason: "Fixture")
        let date = Date.now
        t.batteryVoltage = .measured(40, at: date)
        log.record(t, connected: true, pluggedIn: false, watts: .measured(0, at: date))
        let next = date.addingTimeInterval(2)
        t.batteryVoltage = .measured(39.5, at: next)
        log.record(t, connected: true, pluggedIn: false, watts: .estimated(200, confidence: 1, sampleCount: 2))
        log.record(t, connected: true, pluggedIn: false, watts: .measured(-200, at: next))
        XCTAssertTrue(log.samples.isEmpty)
        log.record(t, connected: true, pluggedIn: false, watts: .measured(200, at: next))
        XCTAssertEqual(log.samples.first?.drop.value, 0.5)
        let later = next.addingTimeInterval(61)
        t.batteryVoltage = .measured(39, at: later)
        log.record(t, connected: true, pluggedIn: false, watts: .measured(300, at: later))
        XCTAssertEqual(log.samples.count, 1, "No recent idle voltage, so no new sample")
    }

    func testGroupDeltaRetainsSourceAndGroupOrder() throws {
        let date = Date.now
        let values = BatteryLog.deltas(.stale([3.91, 3.9, 3.92], lastMeasured: date))
        XCTAssertEqual(values.provenance, .stale(lastMeasured: date))
        XCTAssertEqual(try XCTUnwrap(values.value).map { $0.rounded() }, [10, 0, 20])
        XCTAssertNil(BatteryLog.deltas(.measured([], at: date)).value)
    }

    func testChargingSessionRequiresObservedUnplug() {
        var log = BatteryLog()
        var t = ScooterTelemetry.unavailable(reason: "Fixture")
        t.stateOfChargePercent = .measured(82, at: .now)
        for plugged in [true, true, false, false] {
            log.record(t, connected: true, pluggedIn: plugged, watts: t.powerWatts)
        }
        XCTAssertEqual(log.peaks.count, 1)
        XCTAssertEqual(log.peaks.first?.value, 82)
    }

    func testRideErrorsKeepSignConfidenceAndDistanceRequirement() {
        let date = Date.now
        let forecast = TripMetrics(arrival: .estimated(date, confidence: 0.4, sampleCount: 2),
                                   energyWh: .estimated(30, confidence: 0.8, sampleCount: 4),
                                   arrivalSoCPercent: .estimated(80, confidence: 0.7, sampleCount: 4))
        let outcome = TripMetrics(arrival: .measured(date.addingTimeInterval(-90), at: date),
                                  energyWh: .measured(36, at: date),
                                  arrivalSoCPercent: .measured(78, at: date))
        let trip = TripRecord(rideStartedAt: date, predicted: forecast, actual: outcome)
        XCTAssertNil(RideComparison(trip).delta(.efficiency).value)
        trip.distanceMiles = .measured(2, at: date)
        let ride = RideComparison(trip)
        XCTAssertEqual(ride.delta(.efficiency).value, 3)
        XCTAssertEqual(ride.delta(.charge).value, -2)
        XCTAssertEqual(ride.delta(.arrival).value, -1.5)
        XCTAssertTrue(RideComparison.weak(ride.delta(.arrival)))
        trip.actual.arrival = .stale(date, lastMeasured: date)
        XCTAssertNil(RideComparison(trip).delta(.arrival).value)
    }
}
