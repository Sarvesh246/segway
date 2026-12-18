import Foundation
import Synchronization
import XCTest
@testable import E3Cockpit

@MainActor
final class BLEPhase1ActorTests: XCTestCase, @unchecked Sendable {
    func testFastPollAndManualReadSerializeAllGATTWrites() async throws {
        let link = BLETestLink()
        let (map, speed, manual) = try registers()
        let actor = ScooterBLEActor(link: link, registers: map, fastSpeedKey: speed)
        try await actor.connect(device: UUID(), pairing: BLETestData.pairing)
        link.holdReplies = true
        await actor.setRiding(true)
        try await waitUntil { link.frames.count == 3 }
        let manualRead = Task { await actor.read(manual) }
        await actor.setRiding(false)
        XCTAssertEqual(link.frames.map(\.opcode), [.preComm, .auth, .read])
        XCTAssertEqual(link.frames.last?.index, 0x11)
        try link.sendWrongLengthRead()
        try link.flushReply()
        try await waitUntil { link.frames.count == 4 }
        XCTAssertEqual(link.frames.map(\.index), [0, 0, 0x11, 0x12])
        try link.flushReply()
        let measurement = await manualRead.value
        XCTAssertEqual(measurement.value, 7)
        XCTAssertEqual(link.counters, [0, 2, 3, 4])
        XCTAssertTrue(link.chunkSizes.allSatisfy { $0 <= 5 })
        XCTAssertNil(link.failure)
        await actor.releaseToSegwayApp()
    }

    func testTimeoutDrainsQueuedReadAndDiscardsObsoleteEventsBeforeReconnect() async throws {
        let link = BLETestLink()
        let (map, first, second) = try registers()
        let actor = ScooterBLEActor(link: link, registers: map)
        let device = UUID()
        try await actor.connect(device: device, pairing: BLETestData.pairing)
        link.holdReplies = true
        link.holdClose = true
        link.acknowledgeWrites = false
        let id = try XCTUnwrap(link.current)
        let start = ContinuousClock.now
        let timedOut = Task { await actor.read(first) }
        try await waitUntil { link.frames.count == 2 && link.chunkSizes.count == 10 }
        let queued = Task { await actor.read(second) }
        link.emit(.writable, for: id) // Cannot act as an acknowledged-write callback.
        try await waitUntil(timeout: .seconds(3)) { link.disconnects.count == 1 }
        XCTAssertGreaterThanOrEqual(start.duration(to: ContinuousClock.now), .milliseconds(1500))
        let firstResult = await timedOut.value
        let secondResult = await queued.value
        XCTAssertNil(firstResult.value)
        XCTAssertNil(secondResult.value)
        XCTAssertEqual(link.frames.count, 2)
        let reconnect = Task { try await actor.connect(device: device, pairing: BLETestData.pairing) }
        link.emit(.wrote, for: id)
        link.emit(.received(Data([0x5A, 0xA5, 0])), for: id)
        try await Task.sleep(for: .milliseconds(30))
        XCTAssertEqual(link.connections.count, 1)
        link.acknowledgeWrites = true
        link.holdReplies = false
        link.holdClose = false
        link.emit(.closed, for: id)
        try await reconnect.value
        link.emit(.closed, for: id)
        let reading = await actor.read(second)
        XCTAssertEqual(reading.value, 7)
        XCTAssertEqual(link.frames.map(\.opcode), [.preComm, .auth, .preComm, .auth, .read])
        XCTAssertEqual(link.counters, [0, 2, 0, 2, 3])
        XCTAssertNil(link.failure)
        await actor.releaseToSegwayApp()
    }

    func testUnacknowledgedWritesResumeOnlyOnWritable() async throws {
        let link = BLETestLink()
        link.withResponse = false
        link.canWrite = false
        let actor = ScooterBLEActor(link: link, registers: .unverifiedEmpty)
        let connect = Task { try await actor.connect(device: UUID(), pairing: BLETestData.pairing) }
        try await waitUntil { link.rejectedWrites == 1 }
        let id = try XCTUnwrap(link.current)
        link.emit(.wrote, for: id)
        link.canWrite = true
        link.emit(.writable, for: id)
        try await connect.value
        XCTAssertEqual(link.frames.map(\.opcode), [.preComm, .auth])
        XCTAssertNil(link.failure)
        await actor.releaseToSegwayApp()
    }

    func testReleaseRejectsReconnectForExactlyFiveMinutes() async throws {
        let link = BLETestLink()
        let clock = Mutex(ContinuousClock.now)
        let actor = ScooterBLEActor(link: link, registers: .unverifiedEmpty, now: { clock.withLock { $0 } })
        let device = UUID()
        let pairing = BLETestData.pairing
        try await actor.connect(device: device, pairing: pairing)
        await actor.releaseToSegwayApp()
        XCTAssertEqual(link.disconnects.count, 1)
        clock.withLock { $0 += .milliseconds(299_999) }
        do {
            try await actor.connect(device: device, pairing: pairing)
            XCTFail("Reconnect succeeded before the suspension expired")
        } catch { XCTAssertEqual(error as? BLEError, .released) }
        XCTAssertEqual(link.connections.count, 1)
        clock.withLock { $0 += .milliseconds(1) }
        try await actor.connect(device: device, pairing: pairing)
        XCTAssertEqual(link.frames.map(\.opcode), [.preComm, .auth, .preComm, .auth])
        await actor.releaseToSegwayApp()
    }

    func testMotionInvalidatesRepairApproval() async throws {
        let link = BLETestLink()
        let actor = ScooterBLEActor(link: link, registers: .unverifiedEmpty)
        let device = UUID()
        try await actor.connect(device: device, pairing: BLETestData.pairing)
        await actor.setRiding(false)
        let warning = try await actor.acknowledgeRepairWarning(device: device)
        let approval = try await actor.confirmRepair(warning: warning)
        await actor.setRiding(true)
        await actor.setRiding(false)
        do {
            try await actor.forceRepair(approval, replacement: Data(repeating: 5, count: 16), forceRepairConfirmation: true)
            XCTFail("Stale repair approval was accepted")
        } catch { XCTAssertEqual(error as? BLEError, .invalidApproval) }
        XCTAssertEqual(link.frames.map(\.opcode), [.preComm, .auth])
        await actor.releaseToSegwayApp()
    }

    func testConfirmedRepairDrainsFastPollBeforeWritingOnFreshSession() async throws {
        let link = BLETestLink()
        let (map, speed, _) = try registers()
        let actor = ScooterBLEActor(link: link, registers: map, fastSpeedKey: speed)
        let device = UUID()
        try await actor.connect(device: device, pairing: BLETestData.pairing)
        link.holdReplies = true
        await actor.setRiding(true)
        try await waitUntil { link.frames.count == 3 }
        await actor.setRiding(false)
        let warning = try await actor.acknowledgeRepairWarning(device: device)
        let approval = try await actor.confirmRepair(warning: warning)
        let replacement = Data(repeating: 0x36, count: 16)
        link.expectRepairOnNextConnection = true
        let saved = try await actor.forceRepair(approval, replacement: replacement, forceRepairConfirmation: true)
        XCTAssertEqual(saved.password, replacement)
        XCTAssertEqual(link.frames.map(\.opcode), [.preComm, .auth, .read, .preComm, .setPwd, .auth])
        XCTAssertEqual(link.counters, [0, 2, 3, 0, 2, 3])
        XCTAssertEqual(link.disconnects, [link.connections[0]])
        XCTAssertNil(link.failure)
        do {
            try await actor.forceRepair(approval, replacement: replacement, forceRepairConfirmation: true)
            XCTFail("A consumed approval was accepted again")
        } catch { XCTAssertEqual(error as? BLEError, .invalidApproval) }
        await actor.releaseToSegwayApp()
    }

    func testReconnectRejectsReusedCounterDomainBeforeAUTH() async throws {
        let link = BLETestLink()
        link.fixedChallenge = Data(repeating: 8, count: 16)
        let actor = ScooterBLEActor(link: link, registers: .unverifiedEmpty)
        let device = UUID()
        try await actor.connect(device: device, pairing: BLETestData.pairing)
        do {
            try await actor.connect(device: device, pairing: BLETestData.pairing)
            XCTFail("Repeated key and nonce prefix were accepted")
        } catch { XCTAssertEqual(error as? CryptoError, .replay) }
        XCTAssertEqual(link.frames.map(\.opcode), [.preComm, .auth, .preComm])
        await actor.releaseToSegwayApp()
    }

    func testReleaseDuringConnectDrainsReadyWaiterAndRejectsLateReady() async throws {
        let link = BLETestLink()
        link.holdReady = true
        let actor = ScooterBLEActor(link: link, registers: .unverifiedEmpty)
        let device = UUID()
        let connect = Task { try await actor.connect(device: device, pairing: BLETestData.pairing) }
        try await waitUntil { link.connections.count == 1 }
        let old = try XCTUnwrap(link.current)
        do {
            try await actor.connect(device: device, pairing: BLETestData.pairing)
            XCTFail("A second connect replaced a pending connection")
        } catch { XCTAssertEqual(error as? BLEError, .busy) }
        await actor.releaseToSegwayApp()
        link.emit(.ready(maxWriteBytes: 5, withResponse: true), for: old)
        do {
            try await connect.value
            XCTFail("The pending connection outlived release")
        } catch { XCTAssertEqual(error as? BLEError, .released) }
        XCTAssertTrue(link.chunkSizes.isEmpty)
        XCTAssertEqual(link.disconnects, [old])
    }

    func testStandbySilentControllerKeepsSessionAliveAndOpenAccWakes() async throws {
        let link = BLETestLink()
        link.useSharedCounter = true
        link.silentBoards = [ScooterBLEConstants.controller]
        link.boardPayloads[0x214D] = Data([0, 0])
        link.openAccWakesPayload = Data([0x5F, 0x00])
        let actor = ScooterBLEActor(link: link, registers: try .bundled())
        try await actor.connect(device: UUID(), pairing: BLETestData.pairing)
        for _ in 0..<400 {
            let sample = await actor.snapshot().3
            if sample.isScooterAwake.live == false { break }
            try await Task.sleep(for: .milliseconds(25))
        }
        XCTAssertEqual(link.frames.dropFirst(2).first?.index, 0x4D)
        let controllerFrames = link.frames.filter { $0.destination == ScooterBLEConstants.controller }
        XCTAssertTrue(controllerFrames.allSatisfy { $0.opcode == .read && $0.index == 0xB4 })
        let standbySession = await actor.snapshot().0
        XCTAssertNotNil(standbySession)
        let wake = await actor.wakeScooter(readbackDelay: .milliseconds(10))
        if case .confirmed(let msg, _) = wake {
            XCTAssertEqual(msg, "Scooter powered on")
        } else {
            XCTFail("Expected scooter powered on, got \(wake)")
        }
        let awakeSample = await actor.snapshot().3
        XCTAssertEqual(awakeSample.isScooterAwake.live, true)
        XCTAssertEqual(awakeSample.stateOfChargePercent.live, 95)
        await actor.releaseToSegwayApp()
    }

    private func registers() throws -> (RegisterMap, RegisterKey<Double>, RegisterKey<Double>) {
        let speed = BLETestRegisters.key("speed", register: 0x11, length: 1) { Double($0[$0.startIndex]) }
        let manual = BLETestRegisters.key("manual", register: 0x12, length: 1) { Double($0[$0.startIndex]) }
        let map = try BLETestRegisters.map([("speed", 0x11, 1), ("manual", 0x12, 1)])
        return (map, speed, manual)
    }

    private func waitUntil(timeout: Duration = .seconds(1), _ predicate: () -> Bool) async throws {
        let deadline = ContinuousClock.now + timeout
        while !predicate() {
            guard ContinuousClock.now < deadline else {
                XCTFail("Timed out waiting for a GATT event")
                throw BLEError.timeout
            }
            try await Task.sleep(for: .milliseconds(5))
        }
    }
}
