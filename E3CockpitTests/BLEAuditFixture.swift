import Dispatch
import Foundation
import XCTest
@testable import E3Cockpit

enum BLEAuditFixture {
    static let challenge = Data(repeating: 0x33, count: 16)
    private static let replacement = Data(repeating: 0x44, count: 16)

    static func checkUnacceptedReplies() throws {
        var manager = HandshakeManager()
        let initial = try manager.beginRepair(BLETestData.pairing, replacement: replacement,
                                              forceRepairConfirmation: true)
        XCTAssertEqual(try manager.reserveTX(for: initial), 0)
        let setPwd = try XCTUnwrap(manager.accept(BLETestData.preComm(challenge), counter: 0))
        XCTAssertEqual(try manager.reserveTX(for: setPwd), 2)
        for (index, error): (UInt8, HandshakeError) in [(0, .pending), (2, .rejected)] {
            var attempt = manager
            XCTAssertThrowsError(try attempt.accept(BLETestData.reply(.setPwd, index: index), counter: 5)) {
                XCTAssertEqual($0 as? HandshakeError, error)
            }
            XCTAssertEqual(attempt.lastRX, 0)
        }
        let auth = try XCTUnwrap(manager.accept(BLETestData.reply(.setPwd, index: 1), counter: 5))
        XCTAssertEqual(try manager.reserveTX(for: auth), 3)
        XCTAssertThrowsError(try manager.accept(BLETestData.reply(.auth, index: 0), counter: 6)) {
            XCTAssertEqual($0 as? HandshakeError, .authenticationDenied)
        }
        XCTAssertEqual(manager.lastRX, 5)
    }

    @MainActor static func checkInterruptedRepair(streamEnds: Bool) async throws {
        let link = AcquisitionLink()
        let actor = ScooterBLEActor(link: link, registers: .unverifiedEmpty)
        let device = UUID()
        try await actor.connect(device: device, pairing: BLETestData.pairing)
        let originalChunks = link.base.chunkSizes
        let approval = try await approveRepair(on: actor, device: device)
        // Preserve the real consumer while forcing establish to acquire a stream again.
        let detached = await actor.detachEventConsumerForTest()
        let consumer = try XCTUnwrap(detached)
        link.onAcquire = {
            if streamEnds { link.base.finishEvents() }
            let completed = DispatchSemaphore(value: 0)
            Task.detached {
                defer { completed.signal() }
                if streamEnds {
                    await consumer.value
                } else {
                    await actor.setRiding(true)
                }
            }
            // Hold the MainActor getter until the independent actor operation has completed.
            XCTAssertEqual(completed.wait(timeout: .now() + 2), .success)
        }
        let repair = try await startRepair(on: actor, approval: approval, link: link.base)
        do {
            _ = try await repair.value
            XCTFail("Interrupted repair unexpectedly succeeded")
        } catch {
            XCTAssertEqual(error as? BLEError, streamEnds ? .unavailable : .invalidApproval)
        }
        XCTAssertEqual(link.acquisitions, 2)
        XCTAssertEqual(link.base.connections.count, 1)
        XCTAssertEqual(link.base.chunkSizes, originalChunks)
        XCTAssertEqual(link.base.frames.map(\.opcode), [.preComm, .auth])
        link.base.finishEvents()
        await consumer.value
    }

    @MainActor static func checkRejectedPasswordWrite() async throws {
        let link = BLETestLink()
        let actor = ScooterBLEActor(link: link, registers: .unverifiedEmpty)
        let device = UUID()
        try await actor.connect(device: device, pairing: BLETestData.pairing)
        let request = try await actor.stageUnapprovedPasswordWrite(challenge: challenge, replacement: replacement)
        await expectPasswordWriteRejection(on: actor, request: request)
        XCTAssertEqual(link.counters, [0, 2])

        // A retry with the same pairing name and challenge needs the rejected write's nonce domain.
        try await actor.connect(device: device, pairing: BLETestData.pairing)
        let retry = try await approveRepair(on: actor, device: device)
        link.fixedChallenge = challenge
        link.expectRepairOnNextConnection = true
        let repair = try await startRepair(on: actor, approval: retry, link: link)
        let pairing = try await repair.value
        XCTAssertEqual(pairing.password, replacement)
        XCTAssertEqual(link.frames.suffix(3).map(\.opcode), [.preComm, .setPwd, .auth])
        XCTAssertEqual(Array(link.counters.suffix(3)), [0, 2, 3])

        // Reserving twice would throw invalidState. Approval must be checked before that reservation.
        let duplicate = try await actor.stageUnapprovedPasswordWrite(
            challenge: challenge, replacement: replacement, reserveTX: true
        )
        await expectPasswordWriteRejection(on: actor, request: duplicate)
        XCTAssertEqual(link.frames.filter { $0.opcode == .setPwd }.count, 1)
        await actor.releaseToSegwayApp()
        link.finishEvents()
    }

    private static func expectPasswordWriteRejection(on actor: ScooterBLEActor, request: Frame) async {
        do {
            _ = try await actor.enqueue(request)
            XCTFail("Unapproved password write succeeded")
        } catch {
            XCTAssertEqual(error as? BLEError, .invalidApproval)
        }
    }

    private static func approveRepair(on actor: ScooterBLEActor, device: UUID) async throws -> RepairApproval {
        await actor.setRiding(false)
        let warning = try await actor.acknowledgeRepairWarning(device: device)
        return try await actor.confirmRepair(warning: warning)
    }

    @MainActor private static func startRepair(
        on actor: ScooterBLEActor, approval: RepairApproval, link: BLETestLink
    ) async throws -> Task<Pairing, any Error> {
        let previousSession = try XCTUnwrap(link.current)
        link.holdClose = true
        let repair = Task {
            try await actor.forceRepair(approval, replacement: replacement, forceRepairConfirmation: true)
        }
        let deadline = ContinuousClock.now + .seconds(2)
        while !link.disconnects.contains(previousSession) {
            guard ContinuousClock.now < deadline else {
                repair.cancel()
                throw BLEError.timeout
            }
            try await Task.sleep(for: .milliseconds(5))
        }
        // Invalidation clears the motion sample. Supply stationarity before delivering the close event.
        await actor.setRiding(false)
        link.holdClose = false
        link.emit(.closed, for: previousSession)
        return repair
    }
}

@MainActor private final class AcquisitionLink: GATTLink {
    let base = BLETestLink()
    var onAcquire: (() -> Void)?
    private(set) var acquisitions = 0
    private var replacementEvents: AsyncStream<(UUID, LinkEvent)>.Continuation?

    var events: AsyncStream<(UUID, LinkEvent)> {
        acquisitions += 1
        guard let callback = onAcquire else { return base.events }
        onAcquire = nil
        // The new stream stays open even if the original consumer observes termination.
        let (stream, continuation) = AsyncStream<(UUID, LinkEvent)>.makeStream()
        replacementEvents = continuation
        callback()
        return stream
    }

    func connect(device: UUID, session: UUID) {
        base.connect(device: device, session: session)
        replacementEvents?.finish()
    }

    func write(_ chunk: Data, session: UUID) -> Bool { base.write(chunk, session: session) }
    func disconnect(session: UUID) { base.disconnect(session: session) }
}

private extension ScooterBLEActor {
    func detachEventConsumerForTest() -> Task<Void, Never>? {
        defer { eventTask = nil }
        return eventTask
    }

    func stageUnapprovedPasswordWrite(
        challenge: Data, replacement: Data, reserveTX: Bool = false
    ) throws -> Frame {
        var manager = HandshakeManager()
        let initial = try manager.beginRepair(BLETestData.pairing, replacement: replacement,
                                              forceRepairConfirmation: true)
        _ = try manager.reserveTX(for: initial)
        let request = try XCTUnwrap(manager.accept(BLETestData.preComm(challenge), counter: 0))
        if reserveTX { _ = try manager.reserveTX(for: request) }
        handshake = manager
        return request
    }
}
