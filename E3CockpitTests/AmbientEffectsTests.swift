import Foundation
import XCTest
@testable import E3Cockpit

final class AmbientEffectsTests: XCTestCase {
    private func makeSuite() -> String {
        let name = "AmbientEffectsTests.\(UUID().uuidString)"
        UserDefaults(suiteName: name)?.removePersistentDomain(forName: name)
        return name
    }

    private func readyBoardPayloads(drive: UInt8 = 2, enabled: UInt8 = 1) -> [UInt16: Data] {
        [
            0x20B5: Data([0, 0]),
            0x20B4: Data([0x61, 0]),
            0x2075: Data([1, 0]),
            0x078C: Data([0x16, 0x10]),
            0x20B7: Data([0x38, 0x38, 0, 0]),
            0x208D: Data([enabled, 0]),
            0x208A: Data([1, 0]),
            0x208B: Data([drive, 0]),
            0x208C: Data([3, 0]),
            0x07A0: Data([0x1a, 0x10, 0x17, 0x10, 0x14, 0x10, 0x17, 0x10, 0x14, 0x10,
                          0x16, 0x10, 0x14, 0x10, 0x17, 0x10, 0x14, 0x10, 0x15, 0x10, 0, 0, 0, 0, 0, 0])
        ]
    }

    @MainActor
    private func connectedActor(
        suite: String,
        drive: UInt8 = 2,
        enabled: UInt8 = 1
    ) async throws -> (ScooterBLEActor, BLETestLink) {
        let link = BLETestLink()
        link.useSharedCounter = true
        link.boardPayloads = readyBoardPayloads(drive: drive, enabled: enabled)
        let actor = ScooterBLEActor(
            link: link,
            registers: try .bundled(),
            ambientCooldown: AmbientCooldownStore(suiteName: suite)
        )
        try await actor.connect(device: UUID(), pairing: BLETestData.pairing)
        for _ in 0..<100 {
            let sample = await actor.snapshot().3
            if sample.ambient.drive.live != nil && sample.speedMPH.live == 0 { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        return (actor, link)
    }

    func testHandshakeAllowlistsValidatedControlWritesOnly() throws {
        var handshake = HandshakeManager()
        let pre = try handshake.begin(BLETestData.pairing)
        _ = try handshake.reserveTX(for: pre)
        let auth = try XCTUnwrap(try handshake.accept(BLETestData.preComm(Data(repeating: 1, count: 16)), counter: 0))
        _ = try handshake.reserveTX(for: auth)
        XCTAssertNil(try handshake.accept(BLETestData.reply(.auth, index: 1), counter: 2))

        let allowed: [Frame] = [
            Frame(source: 0x3E, destination: 0x20, opcode: .writeNR, index: 0x8B, payload: Data([3, 0])),
            Frame(source: 0x3E, destination: 0x20, opcode: .writeNR, index: 0x8A, payload: Data([1, 0])),
            Frame(source: 0x3E, destination: 0x20, opcode: .writeNR, index: 0x8C, payload: Data([3, 0])),
            Frame(source: 0x3E, destination: 0x20, opcode: .writeNR, index: 0x8D, payload: Data([1, 0])),
            Frame(source: 0x3E, destination: 0x20, opcode: .writeNR, index: 0x75, payload: Data([2, 0])),
            Frame(source: 0x3E, destination: 0x20, opcode: .writeNR, index: 0x7A, payload: Data([1, 0])),
            Frame(source: 0x3E, destination: 0x20, opcode: .writeNR, index: 0x70, payload: Data([1])),
            Frame(source: 0x3E, destination: 0x21, opcode: .writeNR, index: 0x1C, payload: Data([1, 0])),
            Frame(source: 0x3E, destination: 0x21, opcode: .openAcc, index: 0x01, payload: Data())
        ]
        var expectedCounter: UInt16 = 3
        for valid in allowed {
            XCTAssertEqual(try handshake.reserveTX(for: valid), expectedCounter)
            expectedCounter += 1
        }

        let invalidTargets: [Frame] = [
            Frame(source: 0x3E, destination: 0x20, opcode: .writeNR, index: 0x99, payload: Data([1, 0])),
            Frame(source: 0x3E, destination: 0x20, opcode: .writeNR, index: 0x8B, payload: Data([4, 0])),
            Frame(source: 0x3E, destination: 0x20, opcode: .writeNR, index: 0x8B, payload: Data([0, 0])),
            Frame(source: 0x3E, destination: 0x20, opcode: .writeNR, index: 0x75, payload: Data([4, 0])),
            Frame(source: 0x3E, destination: 0x20, opcode: .writeNR, index: 0x8D, payload: Data([2, 0])),
            Frame(source: 0x3E, destination: 0x21, opcode: .openAcc, index: 0x01, payload: Data([1])),
            Frame(source: 0x3E, destination: 0x20, opcode: .write, index: 0x8B, payload: Data([3, 0]))
        ]
        for bad in invalidTargets {
            XCTAssertThrowsError(try handshake.reserveTX(for: bad))
        }
    }

    @MainActor
    func testConfirmedWriteReadbackAndCooldownPersistenceAcrossReconnect() async throws {
        let suite = makeSuite()
        let (actor, link) = try await connectedActor(suite: suite, drive: 2, enabled: 1)

        let unchanged = await actor.setDriveAmbientEffect(.flowing, readbackDelay: .milliseconds(10))
        XCTAssertEqual(unchanged, .skippedUnchanged)
        XCTAssertTrue(link.writeNRFrames.isEmpty)

        let outcome = await actor.setDriveAmbientEffect(.rainbow, readbackDelay: .milliseconds(10))
        if case .confirmed(let effect, _) = outcome {
            XCTAssertEqual(effect, .rainbow)
        } else {
            XCTFail("Expected confirmed outcome, got \(outcome)")
        }
        XCTAssertEqual(link.writeNRFrames.count, 1)
        let sample = await actor.snapshot().3
        XCTAssertEqual(sample.ambient.drive.live, .rainbow)
        let bypass = await actor.writeControllerSetting(index: 0x8B, value: 1)
        XCTAssertEqual(bypass, .writeFailed)
        let manual = await actor.setAmbientEffect(.flowing, for: .eco)
        guard case .skippedCooldown = manual else { return XCTFail("Manual effect bypassed cooldown") }
        XCTAssertEqual(link.writeNRFrames.count, 1)

        let cooldown = await actor.setDriveAmbientEffect(.breathing, readbackDelay: .milliseconds(10))
        if case .skippedCooldown(let remaining) = cooldown {
            XCTAssertGreaterThan(remaining, 0)
        } else {
            XCTFail("Expected cooldown skip, got \(cooldown)")
        }
        await actor.releaseToSegwayApp()

        // New actor instance (simulating app restart / reconnect) keeps the 30s cooldown.
        let (restarted, _) = try await connectedActor(suite: suite, drive: 3, enabled: 1)
        let afterRestart = await restarted.setDriveAmbientEffect(.breathing, readbackDelay: .milliseconds(10))
        if case .skippedCooldown = afterRestart { } else {
            XCTFail("Expected persisted cooldown after restart, got \(afterRestart)")
        }
        await restarted.releaseToSegwayApp()
    }

    @MainActor
    func testReadbackMismatchNeverAutoRetriesAndReservesCooldown() async throws {
        let suite = makeSuite()
        let (actor, link) = try await connectedActor(suite: suite, drive: 2, enabled: 1)
        link.ignoreNextWriteNR = true

        let outcome = await actor.setDriveAmbientEffect(.rainbow, readbackDelay: .milliseconds(10))
        XCTAssertEqual(outcome, .readbackMismatch(observed: .flowing))
        XCTAssertEqual(link.writeNRFrames.count, 1)

        let cooldown = await actor.setDriveAmbientEffect(.breathing, readbackDelay: .milliseconds(10))
        if case .skippedCooldown = cooldown { } else {
            XCTFail("Expected cooldown after mismatch, got \(cooldown)")
        }
        await actor.releaseToSegwayApp()
    }

    @MainActor
    func testCrawlingBlocksManualEffectAtTheActor() async throws {
        let link = BLETestLink()
        link.useSharedCounter = true
        link.boardPayloads = readyBoardPayloads()
        link.boardPayloads[0x20B5] = Data([1, 0])
        let actor = ScooterBLEActor(link: link, registers: try .bundled(),
                                    ambientCooldown: AmbientCooldownStore(suiteName: makeSuite()))
        try await actor.connect(device: UUID(), pairing: BLETestData.pairing)
        let result = await actor.setAmbientEffect(.rainbow, for: .drive)
        XCTAssertEqual(result, .blockedMovingOrStaleSpeed)
        XCTAssertTrue(link.writeNRFrames.isEmpty)
        await actor.releaseToSegwayApp()
    }

    @MainActor
    func testMotionBetweenQueueAndDispatchBlocksWrite() async throws {
        let suite = makeSuite()
        let (actor, link) = try await connectedActor(suite: suite, drive: 2, enabled: 1)
        await actor.stopPolling()
        link.holdReplies = true
        let readTask = Task { await actor.read(.socPercent) }
        try await Task.sleep(for: .milliseconds(15))

        let writeTask = Task { await actor.setDriveAmbientEffect(.rainbow, readbackDelay: .milliseconds(10)) }
        try await Task.sleep(for: .milliseconds(15))
        await actor.setRiding(true)
        try link.flushReply()
        _ = await readTask.value

        let outcome = await writeTask.value
        XCTAssertEqual(outcome, .blockedMovingOrStaleSpeed)
        XCTAssertTrue(link.writeNRFrames.isEmpty)
        await actor.releaseToSegwayApp()
    }

    @MainActor
    func testDuplicateAndMasterDisabledAndDisconnectedGuards() async throws {
        let suite = makeSuite()
        let disconnected = ScooterBLEActor(
            link: BLETestLink(),
            registers: try .bundled(),
            ambientCooldown: AmbientCooldownStore(suiteName: suite)
        )
        let disconnectedOutcome = await disconnected.setDriveAmbientEffect(.rainbow)
        XCTAssertEqual(disconnectedOutcome, .blockedDisconnected)

        let (disabledActor, _) = try await connectedActor(suite: suite, drive: 2, enabled: 0)
        let disabledOutcome = await disabledActor.setDriveAmbientEffect(.rainbow)
        XCTAssertEqual(disabledOutcome, .blockedMasterDisabled)
        await disabledActor.releaseToSegwayApp()

        let (actor, link) = try await connectedActor(suite: makeSuite(), drive: 2, enabled: 1)
        link.acknowledgeWrites = false
        let first = Task { await actor.setDriveAmbientEffect(.rainbow, readbackDelay: .milliseconds(10)) }
        try await Task.sleep(for: .milliseconds(15))
        let second = await actor.setDriveAmbientEffect(.breathing, readbackDelay: .milliseconds(10))
        XCTAssertEqual(second, .skippedDuplicate)
        if let session = link.current { link.emit(.wrote, for: session) }
        _ = await first.value
        await actor.releaseToSegwayApp()
    }

    @MainActor
    func testRideModeTailLightAndAmbientMasterConfirmViaReadback() async throws {
        let suite = makeSuite()
        let (actor, _) = try await connectedActor(suite: suite, drive: 2, enabled: 0)

        let masterOn = await actor.setAmbientEnabled(true, readbackDelay: .milliseconds(10))
        if case .confirmed(let state, _) = masterOn {
            XCTAssertEqual(state, "On")
        } else {
            XCTFail("Expected confirmed ambient master on, got \(masterOn)")
        }
        let sport = await actor.setRideMode(.sport, readbackDelay: .milliseconds(10))
        if case .confirmed(let modeLabel, _) = sport {
            XCTAssertEqual(modeLabel, "Sport")
        } else {
            XCTFail("Expected confirmed sport mode, got \(sport)")
        }
        let tail = await actor.setTailLightMode(.alwaysOn, readbackDelay: .milliseconds(10))
        if case .confirmed(let label, _) = tail {
            XCTAssertEqual(label, "Always On")
        } else {
            XCTFail("Expected confirmed tail light, got \(tail)")
        }
        await actor.releaseToSegwayApp()
    }
}
