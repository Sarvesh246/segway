import Foundation

extension ScooterBLEActor {
    func read<T: Sendable>(_ key: RegisterKey<T>) async -> ProvenancedValue<T> {
        await read(key, session: session, fast: false)
    }

    func read<T: Sendable>(_ key: RegisterKey<T>, session expected: UUID?, fast: Bool) async -> ProvenancedValue<T> {
        guard let expected, session == expected, handshake.state == .ready,
              !fast || isRiding == true else { return .unavailable(reason: "Not ready") }
        guard let row = try? registers.resolve(key) else { return .unavailable(reason: "Unverified register") }
        guard latest.isScooterAwake.live != false || row.board == ScooterBLEConstants.ble else {
            return .unavailable(reason: "Scooter in standby")
        }
        let request = Frame(source: ScooterBLEConstants.app, destination: row.board,
                            opcode: .read, index: row.register, payload: Data([row.length]))
        if fast, hasPending(request) {
            return .unavailable(reason: "Read already pending")
        }
        let started = ContinuousClock.now
        guard let reply = try? await enqueue(request, fast: fast), session == expected,
              let frame = try? codec.parse(reply.plain) else { return .unavailable(reason: "Read failed") }
        let time = started.duration(to: .now).components
        roundTripMs = Double(time.seconds) * 1000 + Double(time.attoseconds) / 1e15
        return registers.decode(key, row: row, payload: frame.payload, at: Date())
    }

    func enqueue(_ request: Frame, fast: Bool = false) async throws -> Opened {
        let id = UUID()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                guard !Task.isCancelled else { continuation.resume(throwing: CancellationError()); return }
                guard session != nil else { continuation.resume(throwing: BLEError.disconnected); return }
                let entry = BLEPendingRequest(id: id, request: request, fast: fast, wait: .opened(continuation))
                insertByPriority(entry)
                pumpQueue()
            }
        } onCancel: { Task { await self.cancelRequest(id) } }
    }

    func enqueueWriteNR(_ request: Frame) async throws {
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                guard !Task.isCancelled else { continuation.resume(throwing: CancellationError()); return }
                guard session != nil else { continuation.resume(throwing: BLEError.disconnected); return }
                let entry = BLEPendingRequest(id: id, request: request, fast: false, wait: .writeOnly(continuation))
                insertByPriority(entry)
                pumpQueue()
            }
        } onCancel: { Task { await self.cancelRequest(id) } }
    }

    /// Place control writes and priority speed checks ahead of slow background telemetry reads.
    private func insertByPriority(_ entry: BLEPendingRequest) {
        let isControl = entry.request.opcode != .read || entry.request.destination == ScooterBLEConstants.ble
        let isSpeedRead = entry.fast || (entry.request.opcode == .read &&
            entry.request.destination == ScooterBLEConstants.controller &&
            entry.request.index == 0xB5)
        if handshake.state == .ready, isControl || isSpeedRead,
           let split = queue.firstIndex(where: { $0.request.opcode == .read && $0.request.destination != ScooterBLEConstants.ble && !$0.fast && $0.request.index != 0xB5 }) {
            queue.insert(entry, at: split)
        } else {
            queue.append(entry)
        }
    }

    private func cancelRequest(_ id: UUID) {
        if let index = queue.firstIndex(where: { $0.id == id }) {
            queue.remove(at: index).wait.resume(throwing: CancellationError())
        } else if let pending = inFlight?.pending, pending.id == id, pending.request.opcode != .read {
            invalidateSession(CancellationError())
        }
        // A dismissed view can stop waiting for a read. Drain its reply in order
        // so an already transmitted frame never tears down the authenticated link.
    }
}
