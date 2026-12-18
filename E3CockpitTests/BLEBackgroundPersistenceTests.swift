import Foundation
import XCTest
@testable import E3Cockpit

@MainActor
final class BLEBackgroundPersistenceTests: XCTestCase {
    private func makeConnectedManager(
        deviceID: UUID = UUID()
    ) async throws -> (BLETestLink, ScooterBLEConnectionManager, AppState) {
        let link = BLETestLink()
        link.useSharedCounter = true
        link.boardPayloads[0x214D] = Data([0x01, 0x00])
        link.boardPayloads[0x20B4] = Data([88, 0x00])
        link.boardPayloads[0x20B5] = Data([0x00, 0x00])
        link.boardPayloads[0x2075] = Data([0x01, 0x00])

        let manager = ScooterBLEConnectionManager(
            testLink: link,
            registers: try .bundled(),
            loadPairing: { BLETestData.pairing }
        )
        let appState = AppState(bleActor: manager.actor, bleManager: manager)
        await manager.connect(to: deviceID, appState: appState)
        XCTAssertTrue(appState.isBLEConnected)

        for _ in 0..<80 {
            if appState.ride.data.telemetry.stateOfChargePercent.live == 88 { break }
            try await Task.sleep(for: .milliseconds(15))
        }
        return (link, manager, appState)
    }

    func testBackgroundPausesPollingAndDrainsReadsWithoutDisconnecting() async throws {
        let (link, manager, appState) = try await makeConnectedManager()
        let initialSession = await manager.actor.session
        let initialTX = await manager.actor.handshake.lastTX
        let initialRX = await manager.actor.handshake.lastRX

        // Hold replies so a background read is in-flight when entering .background.
        link.holdReplies = true
        let pendingRead = Task { await manager.actor.read(.voltage) }
        for _ in 0..<20 {
            if await manager.actor.inFlight != nil { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertTrue(appState.isBLEConnected)

        manager.handleScenePhase(.background, appState: appState, keepAliveForRide: false)
        let readResult = await pendingRead.value
        XCTAssertNil(readResult.live)
        for _ in 0..<40 {
            if await manager.actor.isPollingPaused { break }
            try await Task.sleep(for: .milliseconds(5))
        }

        let paused = await manager.actor.isPollingPaused
        let afterSession = await manager.actor.session
        let handshakeState = await manager.actor.handshake.state
        let timeouts = await manager.actor.consecutiveReadTimeouts
        let degraded = await manager.actor.signalDegraded
        let afterTX = await manager.actor.handshake.lastTX
        let afterRX = await manager.actor.handshake.lastRX

        XCTAssertTrue(paused)
        XCTAssertTrue(manager.isPollingPaused)
        XCTAssertEqual(link.rssiPausedCount, 1)
        XCTAssertTrue(link.disconnects.isEmpty)
        XCTAssertEqual(afterSession, initialSession)
        XCTAssertEqual(handshakeState, .ready)
        XCTAssertEqual(timeouts, 0)
        XCTAssertFalse(degraded)
        XCTAssertGreaterThanOrEqual(afterTX, initialTX)
        XCTAssertEqual(afterRX, initialRX)
        XCTAssertTrue(appState.isBLEConnected)

        link.holdReplies = false
        await manager.actor.releaseToSegwayApp()
    }

    func testReturningToActiveResumesPollingWithoutReauthenticating() async throws {
        let (link, manager, appState) = try await makeConnectedManager()
        let initialSession = await manager.actor.session
        let authCountBefore = link.frames.filter { $0.opcode == .auth }.count
        XCTAssertEqual(link.connections.count, 1)
        XCTAssertEqual(authCountBefore, 1)

        manager.handleScenePhase(.background, appState: appState, keepAliveForRide: false)
        try await Task.sleep(for: .milliseconds(40))
        let framesWhilePaused = link.frames.count

        // Update SoC payload so we can verify a fresh dashboard read runs immediately on .active.
        link.boardPayloads[0x20B4] = Data([91, 0x00])
        manager.handleScenePhase(.active, appState: appState, keepAliveForRide: false)

        for _ in 0..<80 {
            if appState.ride.data.telemetry.stateOfChargePercent.live == 91 { break }
            try await Task.sleep(for: .milliseconds(15))
        }

        let afterSession = await manager.actor.session
        let authCountAfter = link.frames.filter { $0.opcode == .auth }.count

        XCTAssertFalse(manager.isPollingPaused)
        XCTAssertEqual(link.rssiResumedCount, 1)
        XCTAssertEqual(afterSession, initialSession)
        XCTAssertEqual(link.connections.count, 1)
        XCTAssertEqual(authCountAfter, 1)
        XCTAssertGreaterThan(link.frames.count, framesWhilePaused)
        XCTAssertEqual(appState.ride.data.telemetry.stateOfChargePercent.live, 91)

        await manager.actor.releaseToSegwayApp()
    }

    func testUnexpectedDisconnectInBackgroundQueuesPendingConnect() async throws {
        let deviceID = UUID()
        let (link, manager, appState) = try await makeConnectedManager(deviceID: deviceID)
        let rawSession = await manager.actor.session
        let session = try XCTUnwrap(rawSession)

        manager.handleScenePhase(.background, appState: appState, keepAliveForRide: false)
        try await Task.sleep(for: .milliseconds(30))

        // Simulate a genuine peripheral drop in the background.
        link.emit(.closed, for: session)
        manager.handleUnexpectedDisconnect(deviceID: deviceID)
        try await Task.sleep(for: .milliseconds(30))

        XCTAssertFalse(appState.isBLEConnected)
        XCTAssertEqual(link.pendingBackgroundConnects, [deviceID])
    }

    func testBackgroundWithActiveRideKeepsPollingActive() async throws {
        let (link, manager, appState) = try await makeConnectedManager()
        manager.handleScenePhase(.background, appState: appState, keepAliveForRide: true)
        try await Task.sleep(for: .milliseconds(30))

        let paused = await manager.actor.isPollingPaused
        XCTAssertFalse(paused)
        XCTAssertFalse(manager.isPollingPaused)
        XCTAssertEqual(link.rssiPausedCount, 0)
        XCTAssertTrue(link.disconnects.isEmpty)

        await manager.actor.releaseToSegwayApp()
    }
}
