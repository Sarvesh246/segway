import Foundation
import XCTest
@testable import E3Cockpit

final class CockpitRideTests: XCTestCase {
    func testMotionLockPrecedesAutomaticActivation() async {
        await MainActor.run {
            let ride = CockpitRide()
            ride.data.connected = true
            for speed in [0.0, 0.1, 0.8, 2, 2.01, 18] {
                ride.data.telemetry.speedMPH = .measured(speed, at: .now)
                XCTAssertEqual(ride.data.moving, speed >= ParkedSnapshot.stationaryDeadbandMPH)
                XCTAssertEqual(ride.autoActivate, speed > 2)
            }
            ride.data.connected = false
            XCTAssertFalse(ride.autoActivate)
            XCTAssertFalse(ride.data.moving)
            XCTAssertTrue(ride.data.telemetry.speedMPH.displayed(connected: false).provenance.isStale)
        }
    }

    func testUnknownPowerDirectionAndDisconnect() async {
        await MainActor.run {
            let ride = CockpitRide()
            ride.data.connected = true
            ride.data.telemetry.powerWatts = .measured(240, at: .now)
            ride.data.telemetry.isHeadlightOn = .measured(true, at: .now)
            XCTAssertNil(ride.watts.value)
            ride.positiveMeansDraw = false
            XCTAssertEqual(ride.watts.value, -240)
            ride.positiveMeansDraw = true
            XCTAssertEqual(ride.watts.value, 240)
            ride.data.connected = false
            XCTAssertTrue(ride.watts.provenance.isStale)
            XCTAssertNil(ride.headlight)
        }
    }

    func testOnlyCurrentRackArrivalStartsWalk() async {
        await MainActor.run {
            let ride = CockpitStop.Leg(turn: .unavailable(reason: "No maneuver"), segments: [],
                                       distanceMiles: .unavailable(reason: "No fix"), kind: .betaBicycle)
            var walk = ride
            walk.kind = .betaWalking
            var stop = CockpitStop(
                rack: .init(title: "Rack", coordinate: .init(latitude: 30, longitude: -96)),
                destination: "Lab", ride: ride, walk: walk, reachedRack: .stale(true, lastMeasured: .now),
                eta: .unavailable(reason: "No ETA"), arrivalPercent: .unavailable(reason: "No battery"),
                finalPercent: .unavailable(reason: "No battery"), roundTrip: false,
                bufferMinutes: .unavailable(reason: "No deadline")
            )
            XCTAssertEqual(stop.leg.kind, .betaBicycle)
            stop.reachedRack = .measured(true, at: .now)
            XCTAssertEqual(stop.leg.kind, .betaWalking)
            stop.walk = nil
            XCTAssertFalse(stop.walking)
        }
    }
}
