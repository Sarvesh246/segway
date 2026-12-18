import Foundation
import Synchronization
import XCTest
@testable import E3Cockpit

private final class MapTestKeychainBackend: KeychainBackend {
    private let storage = Mutex<[String: Data]>([:])

    func read(service: String, account: String) throws -> Data? {
        storage.withLock { $0["\(service)::\(account)"] }
    }

    func write(_ data: Data, service: String, account: String) throws {
        storage.withLock { $0["\(service)::\(account)"] = data }
    }

    func delete(service: String, account: String) throws {
        _ = storage.withLock { $0.removeValue(forKey: "\(service)::\(account)") }
    }
}

final class MapsLiveSessionTests: XCTestCase {
    @MainActor
    func testMapsStateActivatesOnFirstSaveAndFlagsRestartOnlyOnReplacement() {
        let store = KeychainCredentialStore(service: "test.maps", backend: MapTestKeychainBackend())
        let state = MapsState(store: store, isShared: false)
        state.provider = .google
        XCTAssertFalse(state.usesGoogle)
        XCTAssertFalse(state.hasSavedKey)
        XCTAssertFalse(state.isSDKActive)

        var providedKeys: [String] = []
        XCTAssertTrue(state.save("  AIzaTestKey123  ", provideKey: {
            providedKeys.append($0)
            return true
        }))
        XCTAssertEqual(providedKeys, ["AIzaTestKey123"])
        XCTAssertTrue(state.hasSavedKey)
        XCTAssertTrue(state.isSDKActive)
        XCTAssertTrue(state.usesGoogle)
        XCTAssertFalse(state.needsRestartForNewKey)

        XCTAssertTrue(state.save("AIzaSecondKey456", provideKey: {
            providedKeys.append($0)
            return true
        }))
        XCTAssertEqual(providedKeys.count, 1)
        XCTAssertTrue(state.needsRestartForNewKey)
        XCTAssertFalse(state.usesGoogle)

        state.remove()
        XCTAssertFalse(state.hasSavedKey)
        XCTAssertTrue(state.needsRestartForNewKey)
        XCTAssertFalse(state.usesGoogle)
    }

    @MainActor
    func testMapLiveSessionRecomputesRangeWhenBatteryAndLocationArrive() async {
        let ride = CockpitRide()
        let host = Stage6PlanningHost()
        let liveSession = MapLiveSession()

        await liveSession.syncReachability(host: host, ride: ride, templates: [], profile: nil, sdkActive: true)
        XCTAssertNil(ride.planning.maps[.roundTrip]?.bands)

        let now = Date()
        ride.data.connected = true
        ride.data.telemetry.stateOfChargePercent = .measured(76, at: now)
        ride.camera = .measured(.init(target: GeoCoordinate(latitude: 30.618, longitude: -96.338), bearing: 0), at: now)

        await liveSession.syncReachability(host: host, ride: ride, templates: [], profile: nil, sdkActive: true)
        XCTAssertNotNil(ride.planning.maps[.roundTrip]?.bands)
    }

    @MainActor
    func testLocationExpiresAndDoesNotNeedBLE() {
        let ride = CockpitRide()
        let camera = GoogleMapBridgeView.Camera(target: .init(latitude: 30, longitude: -96))
        ride.camera = .measured(camera, at: Date().addingTimeInterval(-45))
        XCTAssertFalse(ride.showPosition)
        ride.camera = .measured(camera, at: .now)
        XCTAssertFalse(ride.data.connected)
        XCTAssertTrue(ride.showPosition)
    }

    @MainActor
    func testModeFallbackKeepsAuthenticatedSession() async throws {
        let link = BLETestLink()
        link.boardPayloads[0x20B5] = Data([0, 0])
        link.boardPayloads[0x2075] = Data([1, 0])
        link.ignoreNextWriteNR = true
        let actor = ScooterBLEActor(link: link, registers: try .bundled())
        try await actor.connect(device: UUID(), pairing: BLETestData.pairing)
        let outcome = await actor.setRideMode(.sport, readbackDelay: .milliseconds(10))
        guard case .readbackMismatch = outcome else { return XCTFail("Unexpected outcome \(outcome)") }
        XCTAssertTrue(link.frames.contains { $0.opcode == .write && $0.index == 0x75 })
        let snapshot = await actor.snapshot()
        XCTAssertNotNil(snapshot.0)
        XCTAssertEqual(snapshot.3.rideMode.live, .drive)
        await actor.releaseToSegwayApp()
    }

    @MainActor
    func testWalkModeAndPowerOffOverBLE() async throws {
        let link = BLETestLink()
        link.boardPayloads[0x20B5] = Data([0x00, 0x00])
        link.boardPayloads[0x2075] = Data([0x01, 0x00])
        let actor = ScooterBLEActor(link: link, registers: try .bundled())
        try await actor.connect(device: UUID(), pairing: BLETestData.pairing)

        let walkOutcome = await actor.setRideMode(.walk, readbackDelay: .milliseconds(10))
        if case .confirmed("Walk", _) = walkOutcome { } else {
            XCTFail("Expected Walk confirmation, got \(walkOutcome)")
        }

        let offOutcome = await actor.powerOffScooter(readbackDelay: .milliseconds(10))
        if case .confirmed("Scooter powered off", _) = offOutcome { } else {
            XCTFail("Expected power off confirmation, got \(offOutcome)")
        }
        let telemetry = await actor.snapshot().3
        XCTAssertEqual(telemetry.isScooterAwake.live, false)
        await actor.releaseToSegwayApp()
    }
}
