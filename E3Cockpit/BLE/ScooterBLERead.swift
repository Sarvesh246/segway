import Foundation

extension ScooterBLEActor {
    func read<T: Sendable>(_ key: RegisterKey<T>) async -> ProvenancedValue<T> {
        await read(key, session: session, fast: false)
    }

    func read<T: Sendable>(_ key: RegisterKey<T>, session expected: UUID?, fast: Bool, allowStandbyProbe: Bool = false, priority: Bool = false) async -> ProvenancedValue<T> {
        guard let expected, session == expected, handshake.state == .ready,
              !fast || isRiding == true else { return .unavailable(reason: "Not ready") }
        guard let row = try? registers.resolve(key) else { return .unavailable(reason: "Unverified register") }
        guard allowStandbyProbe || latest.isScooterAwake.live != false || row.board == ScooterBLEConstants.ble else {
            return .unavailable(reason: "Scooter in standby")
        }
        let request = Frame(source: ScooterBLEConstants.app, destination: row.board,
                            opcode: .read, index: row.register, payload: Data([row.length]))
        if fast, hasPending(request) {
            return .unavailable(reason: "Read already pending")
        }
        let started = ContinuousClock.now
        guard let reply = try? await enqueue(request, fast: fast, priority: priority), session == expected,
              let frame = try? codec.parse(reply.plain) else { return .unavailable(reason: "Read failed") }
        let time = started.duration(to: .now).components
        roundTripMs = Double(time.seconds) * 1000 + Double(time.attoseconds) / 1e15
        return registers.decode(key, row: row, payload: frame.payload, at: Date())
    }

    func enqueue(_ request: Frame, fast: Bool = false, priority: Bool = false, probe: Bool = false) async throws -> Opened {
        let id = UUID()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                guard !Task.isCancelled else { continuation.resume(throwing: CancellationError()); return }
                guard session != nil else { continuation.resume(throwing: BLEError.disconnected); return }
                let entry = BLEPendingRequest(id: id, request: request, fast: fast, probe: probe,
                                              wait: .opened(continuation))
                insertByPriority(entry, highPriority: priority)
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

    /// Place control writes, targeted readbacks, and priority speed checks ahead of slow background telemetry reads.
    private func insertByPriority(_ entry: BLEPendingRequest, highPriority: Bool = false) {
        let isControl = highPriority || entry.request.opcode != .read || entry.request.destination == ScooterBLEConstants.ble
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
        } else if let pending = inFlight?.pending, pending.id == id {
            cancelledIDs.insert(id)
            pending.wait.resume(throwing: CancellationError())
        }
        // Drain any already-transmitted frame in order so view dismissal never tears down the BLE link.
    }

    func completeRequest(_ reply: Opened) {
        guard let current = inFlight else { return }
        consecutiveReadTimeouts = 0; signalDegraded = false
        finishInFlight(current.pending.id, result: .success(reply))
    }

    func completeWriteOnly() {
        guard let current = inFlight else { return }
        consecutiveReadTimeouts = 0; signalDegraded = false
        finishInFlight(current.pending.id, result: .success(nil))
    }

    func expireRequest(_ id: UUID) {
        guard let current = inFlight, current.pending.id == id else { return }
        if (isPollingPaused && current.pending.request.opcode == .read) || cancelledIDs.contains(id) {
            finishInFlight(id, result: .failure(CancellationError()))
            return
        }
        let op = current.pending.request.opcode
        if current.pending.probe {
            // Diagnostic reads of unmapped registers must not count against link health.
            finishInFlight(id, result: .failure(BLEError.timeout))
            return
        }
        let cleanWrite = current.chunks.isEmpty && !current.dispatching && !current.awaitingACK && !current.blocked
        if op == .read && cleanWrite && !current.pending.retried {
            inFlight = nil
            var retry = current.pending; retry.retried = true
            queue.insert(retry, at: 0)
            pumpQueue()
        } else if handshake.state == .ready && cleanWrite &&
                    (op == .openAcc || op == .write || op == .writeNR || op == .bmsSysTime || (op == .read && consecutiveReadTimeouts < 10)) {
            if op == .read {
                consecutiveReadTimeouts += 1
                if consecutiveReadTimeouts >= 2 { signalDegraded = true }
            }
            BLEDiagnosticStore.shared.update {
                $0.consecutiveTimeouts = consecutiveReadTimeouts
                $0.queueDepth = queue.count
            }
            finishInFlight(id, result: .failure(BLEError.timeout))
        } else {
            BLEDiagnosticStore.shared.update { $0.disconnectOrigin = "Request timeout (\(op))" }
            invalidateSession(BLEError.timeout)
        }
    }

    func drainRequests(_ error: any Error) {
        latest = .unavailable(reason: "Disconnected")
        consecutiveReadTimeouts = 0; signalDegraded = false
        roundTripMs = nil; assembler.reset(); currentNonceDomain = nil
        let current = inFlight; let pending = queue
        inFlight = nil; queue.removeAll()
        current?.timer.cancel()
        if let current, cancelledIDs.remove(current.pending.id) == nil { current.pending.wait.resume(throwing: error) }
        pending.forEach { if cancelledIDs.remove($0.id) == nil { $0.wait.resume(throwing: error) } }
        cancelledIDs.removeAll()
    }
}
