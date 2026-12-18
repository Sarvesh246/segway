import Foundation

actor ScooterBLEActor {
    let link: any GATTLink
    let registers: RegisterMap
    var latest = ScooterTelemetry.unavailable(reason: "Waiting for scooter")
    var roundTripMs: Double?
    private let crypto = DefaultEncryption2Crypto()
    let codec = DefaultNinebotFrameCodec()
    var handshake = HandshakeManager()
    private var assembler = FrameAssembler()
    let now: @Sendable () -> ContinuousClock.Instant
    let fastSpeedKey: RegisterKey<Double>
    let ambientCooldown: AmbientCooldownStore
    var session: UUID?
    var gate: BLECommandGate?
    var closing: UUID?
    var disconnectCommand: Task<Void, Never>?
    var transition: UUID?
    var linkWaiter: CheckedContinuation<Void, any Error>?
    var linkTimer: Task<Void, Never>?
    var linkWaitID: UUID?
    var eventTask: Task<Void, Never>?
    var streamEnded = false
    var pollTasks: [Task<Void, Never>] = []
    var releasedUntil: ContinuousClock.Instant?
    var repair = BLERepairState()
    var isRiding: Bool?
    private var maxWriteBytes = 0
    private var writeWithResponse = true
    private var nonceDomains: Set<Data> = []
    private var currentNonceDomain: Data?
    var queue: [BLEPendingRequest] = []
    var inFlight: BLEInFlightRequest?
    var consecutiveReadTimeouts = 0
    var signalDegraded = false
    var cancelledIDs: Set<UUID> = []

    init(link: any GATTLink, registers: RegisterMap,
         now: @escaping @Sendable () -> ContinuousClock.Instant = { ContinuousClock.now },
         fastSpeedKey: RegisterKey<Double> = .speedMPH,
         ambientCooldown: AmbientCooldownStore = AmbientCooldownStore()) {
        self.link = link
        self.registers = registers
        self.now = now
        self.fastSpeedKey = fastSpeedKey
        self.ambientCooldown = ambientCooldown
    }

    func authenticate(_ initial: Frame, session: UUID) async throws {
        guard self.session == session, transition == session, handshake.state == .awaitingPreComm,
              initial.opcode == .preComm, inFlight == nil, queue.isEmpty else { throw BLEError.notReady }
        var next: Frame? = initial
        while let request = next {
            let opened = try await enqueue(request)
            try Task.checkCancellation()
            guard self.session == session else { throw BLEError.disconnected }
            next = try handshake.accept(codec.parse(opened.plain), counter: opened.counter)
        }
    }

    func setRiding(_ active: Bool) {
        isRiding = active
        if active {
            repair.clearApproval()
            if repair.isActive { invalidateSession(BLEError.invalidApproval) }
        } else {
            let dropped = queue.filter(\.fast)
            queue.removeAll(where: \.fast)
            dropped.forEach { $0.wait.resume(throwing: CancellationError()) }
        }
    }

    func hasPending(_ request: Frame) -> Bool {
        inFlight?.pending.request == request || queue.contains { $0.request == request }
    }

    var hasPendingWriteNR: Bool {
        inFlight?.pending.request.opcode == .writeNR || queue.contains { $0.request.opcode == .writeNR }
    }

    func pumpQueue() {
        guard inFlight == nil, !queue.isEmpty, let session else { return }
        let pending = queue.removeFirst()
        if pending.request.opcode == .writeNR || pending.request.opcode == .write || pending.request.opcode == .openAcc {
            let bleCommand = pending.request.destination == ScooterBLEConstants.ble
            let standbySafe = bleCommand && (pending.request.opcode == .openAcc || latest.isScooterAwake.live == false) && isRiding != true
            guard handshake.state == .ready, (hasFreshZeroSpeed || standbySafe) else {
                pending.wait.resume(throwing: AmbientDispatchError.movingOrStaleSpeed)
                pumpQueue(); return
            }
            if pending.request.isAmbientEffectWrite, latest.ambient.enabled.live != true {
                pending.wait.resume(throwing: AmbientDispatchError.masterDisabled)
                pumpQueue(); return
            }
        }
        let timeoutMs = signalDegraded ? 3200 : 2000
        let deadline = ContinuousClock.now + .milliseconds(timeoutMs)
        let timer = Task { [weak self] in
            do { try await ContinuousClock().sleep(until: deadline) } catch { return }
            await self?.expireRequest(pending.id)
        }
        inFlight = BLEInFlightRequest(pending: pending, deadline: deadline, timer: timer)
        do {
            if pending.request.opcode == .setPwd {
                guard repair.isActive, isRiding == false else { throw BLEError.invalidApproval }
            }
            let context = try handshake.context()
            let counter = try handshake.reserveTX(for: pending.request)
            if let domain = crypto.nonceDomain(context), domain != currentNonceDomain {
                guard nonceDomains.insert(domain).inserted else { throw CryptoError.replay }
                currentNonceDomain = domain
            }
            let wire = try crypto.seal(codec.build(pending.request), using: context, counter: counter)
            inFlight?.chunks = try codec.fragments(wire, maxWriteBytes: maxWriteBytes)[...]
            advanceWrite(session)
        } catch { invalidateSession(error) }
    }

    private func advanceWrite(_ session: UUID) {
        guard let current = inFlight, let gate,
              !current.dispatching, !current.awaitingACK, !current.blocked else { return }
        guard ContinuousClock.now < current.deadline else { invalidateSession(BLEError.timeout); return }
        guard let chunk = current.chunks.first else {
            if case .writeOnly = current.pending.wait { completeWriteOnly() }
            else if let reply = current.reply { completeRequest(reply) }
            return
        }
        inFlight?.dispatching = true
        inFlight?.awaitingACK = writeWithResponse
        inFlight?.earlyWake = false
        let id = current.pending.id
        let deadline = current.deadline
        Task { @MainActor [weak self, link] in
            let sent = gate.write(link, chunk: chunk, session: session, deadline: deadline)
            await self?.didWrite(id, session: session, sent: sent)
        }
    }

    private func didWrite(_ id: UUID, session: UUID, sent: Bool) {
        guard let current = inFlight, current.pending.id == id, self.session == session else { return }
        inFlight?.dispatching = false
        if sent {
            inFlight?.chunks.removeFirst()
        } else if writeWithResponse {
            invalidateSession(ContinuousClock.now >= current.deadline ? BLEError.timeout : BLEError.disconnected)
            return
        } else {
            inFlight?.reply = nil
            inFlight?.blocked = !current.earlyWake
        }
        advanceWrite(session)
    }

    func handleTransport(_ event: LinkEvent, session: UUID) {
        switch event {
        case .ready(let size, let acknowledged):
            maxWriteBytes = size
            writeWithResponse = acknowledged
        case .wrote:
            guard writeWithResponse, inFlight?.awaitingACK == true else { return }
            inFlight?.awaitingACK = false
            advanceWrite(session)
        case .writeFailed:
            guard let current = inFlight else { return }
            if handshake.state == .ready {
                consecutiveReadTimeouts += 1
                if consecutiveReadTimeouts >= 2 { signalDegraded = true }
                finishInFlight(current.pending.id, result: .failure(BLEError.timeout))
            } else { invalidateSession(BLEError.disconnected) }
        case .writable:
            guard !writeWithResponse else { return }
            inFlight?.earlyWake = true
            inFlight?.blocked = false
            advanceWrite(session)
        case .received(let data): receive(data, session: session)
        default: break
        }
    }

    private func receive(_ bytes: Data, session: UUID) {
        do {
            for wire in try assembler.append(bytes) {
                guard inFlight != nil || handshake.state == .ready else { continue }
                let opened: Opened
                do {
                    try codec.validateWire(wire)
                    opened = try crypto.open(wire, using: handshake.context(), lastRX: handshake.lastRX)
                } catch CryptoError.replay, CryptoError.wrongMode { continue }
                catch { continue }
                guard let frame = try? codec.parse(opened.plain) else { continue }
                if handshake.state == .awaitingPreComm,
                   frame.source == ScooterBLEConstants.app, frame.opcode == .preComm {
                    throw HandshakeError.rejected
                }
                if handshake.state == .ready, frame.opcode == .notification,
                   frame.source == ScooterBLEConstants.ble, frame.destination == ScooterBLEConstants.app,
                   frame.index == 0, frame.payload.count == 4 {
                    try handshake.commitReadRX(opened.counter)
                    continue
                }
                guard let current = inFlight, current.reply == nil,
                      current.chunks.isEmpty || (current.dispatching && current.chunks.count == 1),
                      current.pending.request.matchesReply(frame) else { continue }
                if handshake.state == .ready { try handshake.commitReadRX(opened.counter) }
                inFlight?.reply = opened
                advanceWrite(session)
            }
        } catch { invalidateSession(error) }
    }

    func finishInFlight(_ id: UUID, result: Result<Opened?, any Error>) {
        guard let current = inFlight, current.pending.id == id else { return }
        inFlight = nil; current.timer.cancel()
        if cancelledIDs.remove(id) == nil {
            switch result {
            case .success(let opened):
                if case .opened(let c) = current.pending.wait, let opened { c.resume(returning: opened) }
                else if case .writeOnly(let c) = current.pending.wait { c.resume() }
            case .failure(let error):
                current.pending.wait.resume(throwing: error)
            }
        }
        if handshake.state == .ready { pumpQueue() }
    }
}
