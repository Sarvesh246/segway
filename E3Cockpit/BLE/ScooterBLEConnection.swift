import Foundation

struct RepairApproval: Sendable, Equatable {
    fileprivate let attempt: UUID
    fileprivate let token: UUID
}

struct BLERepairState {
    fileprivate struct Target: Sendable {
        let device: UUID
        let pairing: Pairing
        let attempt: UUID
    }

    fileprivate var target: Target?
    fileprivate var warning: UUID?
    fileprivate var approval: RepairApproval?
    private(set) var isActive = false

    fileprivate mutating func setActive(_ active: Bool) {
        isActive = active
    }

    mutating func clearApproval() {
        warning = nil
        approval = nil
    }
}

extension ScooterBLEActor {
    func connect(device: UUID, pairing: Pairing) async throws {
        try await establish(device: device, pairing: pairing, replacement: nil)
    }

    func acknowledgeRepairWarning(device: UUID) throws -> UUID {
        guard transition == nil, isRiding == false, repair.target?.device == device else {
            throw BLEError.notReady
        }
        let warning = UUID()
        repair.warning = warning
        repair.approval = nil
        return warning
    }

    func confirmRepair(warning: UUID) throws -> RepairApproval {
        guard transition == nil, isRiding == false,
              let target = repair.target, repair.warning == warning else { throw BLEError.invalidApproval }
        repair.warning = nil
        let approval = RepairApproval(attempt: target.attempt, token: UUID())
        repair.approval = approval
        return approval
    }

    /// Returns the new pairing only after AUTH succeeds so the caller can persist it.
    @discardableResult
    func forceRepair(
        _ approval: RepairApproval, replacement: Data, forceRepairConfirmation: Bool,
        onPasswordAccepted: (@Sendable () -> Void)? = nil
    ) async throws -> Pairing {
        guard forceRepairConfirmation, isRiding == false, repair.approval == approval,
              let target = repair.target, target.attempt == approval.attempt else {
            throw BLEError.invalidApproval
        }
        repair.clearApproval()
        guard replacement.count == 16 else { throw HandshakeError.invalidCredential }
        passwordAccepted = onPasswordAccepted
        defer { passwordAccepted = nil }
        try await establish(device: target.device, pairing: target.pairing, replacement: replacement)
        return Pairing(name: target.pairing.name, serial: target.pairing.serial, password: replacement)
    }

    func releaseToSegwayApp() async {
        releasedUntil = now() + .seconds(300)
        invalidateSession(BLEError.released)
        await disconnectCommand?.value
    }

    /// Ends the Segway Mobility pause early at the rider's request.
    func endReleasePause() { releasedUntil = nil }

    private func establish(device: UUID, pairing: Pairing, replacement: Data?) async throws {
        try checkRelease()
        try Task.checkCancellation()
        guard transition == nil else { throw BLEError.busy }
        let isRepair = replacement != nil
        if isRepair {
            guard isRiding == false else { throw BLEError.invalidApproval }
        }
        let attempt = UUID()
        transition = attempt
        invalidateSession(BLEError.disconnected)
        if isRepair {
            isRiding = false
            repair.setActive(true)
        }
        defer { transition = nil; repair.setActive(false) }

        try await withTaskCancellationHandler {
            do {
                guard !streamEnded else { throw BLEError.unavailable }
                if closing != nil { try await waitForLink(attempt: attempt) }
                try checkAttempt(attempt, isRepair: isRepair)
                if eventTask == nil {
                    let stream = await link.events
                    try checkAttempt(attempt, isRepair: isRepair)
                    eventTask = Task { [weak self] in
                        for await (id, event) in stream { await self?.handleLink(id, event) }
                        await self?.linkStreamEnded()
                    }
                }
                let commandGate = BLECommandGate()
                session = attempt
                gate = commandGate
                try await waitForLink(attempt: attempt, connect: (device, commandGate))
                try checkAttempt(attempt, isRepair: isRepair)
                guard session == attempt else { throw BLEError.disconnected }
                let initial: Frame
                if let replacement {
                    initial = try handshake.beginRepair(pairing, replacement: replacement, forceRepairConfirmation: true)
                } else {
                    initial = try handshake.begin(pairing)
                }
                try await authenticate(initial, session: attempt)
                try checkAttempt(attempt, isRepair: isRepair)
                guard session == attempt else { throw BLEError.disconnected }
                let saved = replacement.map { Pairing(name: pairing.name, serial: pairing.serial, password: $0) } ?? pairing
                repair.target = BLERepairState.Target(device: device, pairing: saved, attempt: attempt)
                startPolling(session: attempt)
            } catch {
                let retainTarget = session == attempt && replacement == nil &&
                    (error as? HandshakeError == .missingPairing || error as? HandshakeError == .authenticationDenied)
                if session == attempt || repair.isActive { invalidateSession(error) }
                if retainTarget {
                    repair.target = BLERepairState.Target(device: device, pairing: pairing, attempt: attempt)
                }
                throw error
            }
        } onCancel: { Task { await self.cancelTransition(attempt) } }
    }

    private func checkRelease() throws {
        if let until = releasedUntil, now() < until { throw BLEError.released }
    }

    private func checkAttempt(_ attempt: UUID, isRepair: Bool) throws {
        try checkRelease()
        try Task.checkCancellation()
        guard !streamEnded else { throw BLEError.unavailable }
        guard transition == attempt else { throw BLEError.disconnected }
        guard !isRepair || (repair.isActive && isRiding == false) else { throw BLEError.invalidApproval }
    }

    private func cancelTransition(_ attempt: UUID) {
        if transition == attempt { invalidateSession(CancellationError()) }
    }

    private func waitForLink(attempt: UUID, connect: (UUID, BLECommandGate)? = nil) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            guard !Task.isCancelled else { continuation.resume(throwing: CancellationError()); return }
            guard linkWaiter == nil else { continuation.resume(throwing: BLEError.busy); return }
            linkWaiter = continuation
            let waitID = UUID()
            linkWaitID = waitID
            let deadline = ContinuousClock.now + .seconds(10)
            linkTimer = Task { [weak self] in
                do { try await ContinuousClock().sleep(until: deadline) } catch { return }
                await self?.linkTimedOut(waitID)
            }
            if let (device, gate) = connect {
                Task { @MainActor [link] in gate.connect(link, device: device, session: attempt) }
            }
        }
    }

    private func linkTimedOut(_ waitID: UUID) {
        if linkWaitID == waitID { invalidateSession(BLEError.timeout) }
    }

    private func finishLinkWait(_ result: Result<Void, any Error>) {
        let waiter = linkWaiter
        linkWaiter = nil
        linkWaitID = nil
        linkTimer?.cancel()
        linkTimer = nil
        waiter?.resume(with: result)
    }

    private func handleLink(_ id: UUID, _ event: LinkEvent) {
        if id == closing {
            // A powered-off central reports .failed and never .closed. Both end the old link.
            switch event {
            case .closed, .failed: finishClosing(id)
            default: break
            }
            return
        }
        guard id == session else { return }
        switch event {
        case .closed:
            BLEDiagnosticStore.shared.record(category: "BLE", message: "Peripheral closed connection")
            BLEDiagnosticStore.shared.update { $0.disconnectOrigin = "Peripheral closed" }
            invalidateSession(BLEError.disconnected, alreadyClosed: true)
        case .failed(let error):
            BLEDiagnosticStore.shared.record(category: "BLE", message: "Link failed: \(error)")
            BLEDiagnosticStore.shared.update { $0.disconnectOrigin = "Link failure: \(error)" }
            invalidateSession(error)
        case .ready(let size, _):
            guard handshake.state == .idle, linkWaiter != nil else { return }
            guard size > 0 else { invalidateSession(BLEError.unavailable); return }
            handleTransport(event, session: id)
            finishLinkWait(.success(()))
        default: handleTransport(event, session: id)
        }
    }

    private func finishClosing(_ id: UUID) {
        guard closing == id else { return }
        closing = nil
        closingTimer?.cancel()
        closingTimer = nil
        finishLinkWait(.success(()))
    }

    private func linkStreamEnded() {
        streamEnded = true
        invalidateSession(BLEError.unavailable)
    }

    func invalidateSession(_ error: any Error, alreadyClosed: Bool = false) {
        let old = session
        session = nil
        gate?.invalidate()
        gate = nil
        repair = BLERepairState()
        isRiding = nil
        isPollingPaused = false
        handshake.reset()
        finishLinkWait(.failure(error))
        pollTasks.forEach { $0.cancel() }
        pollTasks.removeAll()
        drainRequests(error)
        if let old, !alreadyClosed {
            closing = old
            disconnectCommand = Task { @MainActor [link] in link.disconnect(session: old) }
            closingTimer?.cancel()
            closingTimer = Task { [weak self] in
                // Never let a missing disconnect callback block reconnects.
                do { try await Task.sleep(for: .seconds(4)) } catch { return }
                await self?.finishClosing(old)
            }
        }
    }
}
