import Foundation

actor ScooterBLEActor {
    private struct Pending {
        let id: UUID
        let request: Frame
        let fast: Bool
        var retried = false
        let continuation: CheckedContinuation<Opened, any Error>
    }

    private struct InFlight {
        let pending: Pending
        let deadline: ContinuousClock.Instant
        let timer: Task<Void, Never>
        var chunks: ArraySlice<Data> = []
        var dispatching = false
        var awaitingACK = false
        var blocked = false
        var earlyWake = false
        var reply: Opened?
    }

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
    private var queue: [Pending] = []
    private var inFlight: InFlight?

    init(link: any GATTLink, registers: RegisterMap,
         now: @escaping @Sendable () -> ContinuousClock.Instant = { ContinuousClock.now },
         fastSpeedKey: RegisterKey<Double> = .speedMPH) {
        self.link = link
        self.registers = registers
        self.now = now
        self.fastSpeedKey = fastSpeedKey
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
            dropped.forEach { $0.continuation.resume(throwing: CancellationError()) }
        }
    }

    func hasPending(_ request: Frame) -> Bool {
        inFlight?.pending.request == request || queue.contains { $0.request == request }
    }

    func enqueue(_ request: Frame, fast: Bool = false) async throws -> Opened {
        let id = UUID()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                guard !Task.isCancelled else { continuation.resume(throwing: CancellationError()); return }
                guard session != nil else { continuation.resume(throwing: BLEError.disconnected); return }
                queue.append(Pending(id: id, request: request, fast: fast, continuation: continuation))
                pumpQueue()
            }
        } onCancel: { Task { await self.cancelRequest(id) } }
    }

    private func pumpQueue() {
        guard inFlight == nil, !queue.isEmpty, let session else { return }
        let pending = queue.removeFirst()
        let deadline = ContinuousClock.now + .milliseconds(1500)
        let timer = Task { [weak self] in
            do { try await ContinuousClock().sleep(until: deadline) } catch { return }
            await self?.expireRequest(pending.id)
        }
        inFlight = InFlight(pending: pending, deadline: deadline, timer: timer)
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
            if let reply = current.reply { completeRequest(reply) }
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
                try codec.validateWire(wire)
                let opened: Opened
                do { opened = try crypto.open(wire, using: handshake.context(), lastRX: handshake.lastRX) }
                catch CryptoError.replay { continue }
                catch CryptoError.wrongMode { continue }
                let frame = try codec.parse(opened.plain)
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

    private func completeRequest(_ reply: Opened) {
        guard let current = inFlight else { return }
        inFlight = nil
        current.timer.cancel()
        current.pending.continuation.resume(returning: reply)
        if handshake.state == .ready { pumpQueue() }
    }

    private func expireRequest(_ id: UUID) {
        guard let current = inFlight, current.pending.id == id else { return }
        // A status notification can consume the same counter as a read. Retry only
        // after every fragment was sent and acknowledged, with a fresh TX counter.
        if current.pending.request.opcode == .read, current.chunks.isEmpty,
           !current.dispatching, !current.awaitingACK, !current.blocked, !current.pending.retried {
            inFlight = nil
            var retry = current.pending
            retry.retried = true
            queue.insert(retry, at: 0)
            pumpQueue()
        } else { invalidateSession(BLEError.timeout) }
    }

    private func cancelRequest(_ id: UUID) {
        if let index = queue.firstIndex(where: { $0.id == id }) {
            queue.remove(at: index).continuation.resume(throwing: CancellationError())
        } else if inFlight?.pending.id == id { invalidateSession(CancellationError()) }
    }

    func drainRequests(_ error: any Error) {
        latest = .unavailable(reason: "Disconnected")
        roundTripMs = nil
        assembler.reset()
        currentNonceDomain = nil
        let current = inFlight
        let pending = queue
        inFlight = nil
        queue.removeAll()
        current?.timer.cancel()
        current?.pending.continuation.resume(throwing: error)
        pending.forEach { $0.continuation.resume(throwing: error) }
    }
}
