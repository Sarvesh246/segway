import Foundation
import SwiftData
import UIKit
import XCTest
@testable import E3Cockpit

final class ProximityManagerTests: XCTestCase {
    @MainActor
    func testMovingAverageRSSIUnlockThreshold() {
        let manager = ProximityManager(windowSize: 3, targetDistanceMeters: 1.0)
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)

        // Threshold at 1.0m is -59 dBm.
        manager.ingestRSSI(-72, at: t0)
        manager.ingestRSSI(-70, at: t0.addingTimeInterval(1))
        XCTAssertFalse(manager.isWithinUnlockRange)
        XCTAssertFalse(manager.shouldTriggerUnlock(enabled: true, isLocked: true, isMoving: false, now: t0))

        // Invalid 127 RSSI is ignored.
        manager.ingestRSSI(127, at: t0.addingTimeInterval(2))

        // Bring moving average above -59 dBm.
        manager.ingestRSSI(-52, at: t0.addingTimeInterval(3))
        manager.ingestRSSI(-54, at: t0.addingTimeInterval(4))
        manager.ingestRSSI(-55, at: t0.addingTimeInterval(5))
        XCTAssertTrue(manager.isWithinUnlockRange)
        XCTAssertTrue(manager.shouldTriggerUnlock(enabled: true, isLocked: true, isMoving: false, now: t0.addingTimeInterval(5)))
        XCTAssertFalse(manager.shouldTriggerUnlock(enabled: true, isLocked: true, isMoving: true, now: t0.addingTimeInterval(5)))

        manager.markUnlockDispatched(at: t0.addingTimeInterval(5))
        XCTAssertFalse(manager.shouldTriggerUnlock(enabled: true, isLocked: true, isMoving: false, now: t0.addingTimeInterval(6)))
    }

    @MainActor
    func testMutatingTargetDistanceClampsWithoutRecursion() {
        let manager = ProximityManager(targetDistanceMeters: 1.0)
        manager.targetDistanceMeters = 2.5
        XCTAssertEqual(manager.targetDistanceMeters, 2.5)
        manager.targetDistanceMeters = 0.1
        XCTAssertEqual(manager.targetDistanceMeters, 0.5)
        manager.targetDistanceMeters = 9.0
        XCTAssertEqual(manager.targetDistanceMeters, 5.0)
    }

    @MainActor
    func testPhotoAfterRealAppDisconnectAndReconnect() throws {
        let store = try ModelContainer(for: ParkingSpot.self, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let repo = ParkingRepository(container: store)
        let state = AppState()
        let ride = state.ride
        let here = GeoCoordinate(latitude: 30.615, longitude: -96.342)
        ride.camera = .measured(.init(target: here), at: .now)
        var t = ScooterTelemetry.unavailable(reason: "Fixture")
        t.speedMPH = .measured(8, at: .now)
        state.applyLiveTelemetry(t)
        state.handleBLEDisconnected()
        XCTAssertNil(ride.data.parking)

        t.speedMPH = .measured(0, at: .now)
        state.applyLiveTelemetry(t)
        state.handleBLEDisconnected()
        let id = try XCTUnwrap(ride.data.parking?.id)
        XCTAssertThrowsError(try ride.proximity.attachRackPhoto(Data(), to: id, repository: repo, ride: ride))
        XCTAssertTrue(try repo.racks().isEmpty)
        let png = UIGraphicsImageRenderer(size: CGSize(width: 8, height: 8)).pngData { ctx in
            ctx.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
        }
        try ride.proximity.attachRackPhoto(png, to: id, repository: repo, ride: ride)
        let saved = try XCTUnwrap(ride.data.parking?.id)
        XCTAssertEqual(try ParkingRepository(container: store).rack(id: saved).localPhotoData, png)
        XCTAssertNil(ride.proximity.lastPhotoError)
        XCTAssertNotNil(ride.data.photo)
        t.speedMPH = .measured(0.1, at: .now)
        state.applyLiveTelemetry(t)
        XCTAssertNil(ride.data.photo)
        XCTAssertNil(ride.data.parking)
        ride.camera = .measured(.init(target: here), at: .distantPast)
        t.speedMPH = .measured(0, at: .now)
        state.applyLiveTelemetry(t)
        state.handleBLEDisconnected()
        XCTAssertNil(ride.data.parking)
    }

    @MainActor
    func testDisconnectAutoParkAndRackPhoto() throws {
        let config = ModelConfiguration(isStoredInMemoryOnly: true)
        let container = try ModelContainer(for: ParkingSpot.self, configurations: config)
        let repo = ParkingRepository(container: container)

        let ride = CockpitRide()
        let coord = GeoCoordinate(latitude: 30.6151563, longitude: -96.3428973)
        let t0 = Date(timeIntervalSince1970: 1_700_000_500)
        ride.data.telemetry.isLocked = .measured(true, at: t0)

        let manager = ProximityManager()
        let parked = manager.recordDisconnectAutoPark(
            wasConnected: true,
            lastCoordinate: coord,
            at: t0,
            ride: ride,
            repository: repo
        )
        XCTAssertNotNil(parked)
        XCTAssertEqual(ride.data.parking?.coordinate, coord)
        XCTAssertEqual(ride.data.parking?.parkedAt, .measured(t0, at: t0))

        let renderer = UIGraphicsImageRenderer(size: CGSize(width: 8, height: 8))
        let pngData = renderer.pngData { ctx in
            UIColor.white.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
        }
        let rackID = try XCTUnwrap(parked?.id)
        try manager.attachRackPhoto(pngData, filename: "tamu-rack.png", to: rackID, repository: repo, ride: ride)
        XCTAssertEqual(ride.data.parking?.localPhotoFilename, "tamu-rack.png")
        XCTAssertNotNil(ride.data.photo)
    }
}
