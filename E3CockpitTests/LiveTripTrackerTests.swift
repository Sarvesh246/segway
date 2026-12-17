import Foundation
import SwiftData
import XCTest
@testable import E3Cockpit

final class LiveTripTrackerTests: XCTestCase {
    @MainActor
    private final class MockPositioning: TripPositioning {
        var onUpdate: ((GeoCoordinate, Date, Double, Double) -> Void)?
        var onFailure: (() -> Void)?
        var fixedOrigin = GeoCoordinate(latitude: 30.6151563, longitude: -96.3428973)

        func origin() async throws -> GeoCoordinate { fixedOrigin }

        func track(_ update: ((GeoCoordinate, Date, Double, Double) -> Void)?, failure: (() -> Void)?) {
            onUpdate = update
            onFailure = failure
        }
    }

    @MainActor
    func test200mRecalibrationAndRackArrivalWalkingHandoff() {
        let ride = CockpitRide()
        let start = GeoCoordinate(latitude: 30.615000, longitude: -96.343000)
        // ~220m north of start
        let after220m = GeoCoordinate(latitude: 30.616980, longitude: -96.343000)
        let leg = CockpitStop.Leg(
            turn: .estimated(.init(instruction: "Ride north", symbol: "bicycle"), confidence: 0.7, sampleCount: 0),
            segments: [],
            distanceMiles: .estimated(0.5, confidence: 0.8, sampleCount: 0),
            kind: .betaBicycle
        )
        let walkLeg = CockpitStop.Leg(
            turn: .estimated(.init(instruction: "Walk to door", symbol: "figure.walk"), confidence: 0.8, sampleCount: 0),
            segments: [],
            distanceMiles: .estimated(0.05, confidence: 0.8, sampleCount: 0),
            kind: .betaWalking
        )
        ride.stop = CockpitStop(
            rack: .init(title: "Zachry Rack", coordinate: after220m, optionID: nil, isRack: true),
            destination: "ZACH 210",
            ride: leg,
            walk: walkLeg,
            reachedRack: .unavailable(reason: "En route"),
            eta: .estimated(.now.addingTimeInterval(300), confidence: 0.8, sampleCount: 0),
            arrivalPercent: .estimated(70, confidence: 0.5, sampleCount: 0),
            finalPercent: .estimated(70, confidence: 0.5, sampleCount: 0),
            roundTrip: false,
            bufferMinutes: .unavailable(reason: "No buffer")
        )

        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        var telemetry = ScooterTelemetry.unavailable(reason: "Init")
        telemetry.stateOfChargePercent = .measured(80, at: t0)
        telemetry.speedMPH = .measured(12, at: t0)
        ride.data.connected = true
        ride.data.telemetry = telemetry

        let location = MockPositioning()
        let tracker = LiveTripTracker(ride: ride, location: location, usableCapacityWh: 340)
        tracker.startTracking(plannedRouteWh: 40, now: t0)

        location.onUpdate?(start, t0, 0, 5)
        XCTAssertEqual(tracker.recalibration.completedSegments, 0)
        XCTAssertEqual(ride.stop?.walking, false)

        let t1 = t0.addingTimeInterval(45)
        telemetry.stateOfChargePercent = .measured(76, at: t1)
        ride.data.telemetry = telemetry
        location.onUpdate?(after220m, t1, 0, 5)

        XCTAssertEqual(tracker.recalibration.completedSegments, 1)
        XCTAssertEqual(tracker.recalibration.measuredWhUsed.value ?? -1, 13.6, accuracy: 0.2)
        XCTAssertEqual(ride.stop?.walking, true)
        XCTAssertEqual(tracker.samples.count, 2)

        let metrics = tracker.stopTracking(at: t1.addingTimeInterval(10))
        XCTAssertEqual(metrics.arrivalSoCPercent.live, 76)
        XCTAssertFalse(tracker.isTracking)
    }

    @MainActor
    func testHistorySkipsStationarySessionsAndSavesOnce() throws {
        let container = try ModelContainer(for: TripRecord.self, configurations: .init(isStoredInMemoryOnly: true))
        let ride = CockpitRide()
        let location = MockPositioning()
        let tracker = LiveTripTracker(ride: ride, location: location)
        ride.liveTracker = tracker
        tracker.startTracking()
        location.onUpdate?(location.fixedOrigin, .now, 0, 4)
        ride.finishRecording(in: container)
        XCTAssertEqual(try container.mainContext.fetchCount(FetchDescriptor<TripRecord>()), 0)
        tracker.startTracking()
        location.onUpdate?(location.fixedOrigin, .now, 0, 4)
        location.onUpdate?(.init(latitude: 30.616, longitude: -96.3428973), .now, 0, 5)
        ride.finishRecording(in: container)
        ride.finishRecording(in: container)
        let records = try container.mainContext.fetch(FetchDescriptor<TripRecord>())
        XCTAssertEqual(records.count, 1)
        XCTAssertGreaterThan(records.first?.distanceMiles?.live ?? 0, 0)
    }
}
