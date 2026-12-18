import Foundation

enum ControlWriteOutcome: Equatable, Sendable {
    case confirmed(String, at: Date)
    case sent(String, at: Date)
    case blockedMovingOrStaleSpeed
    case blockedDisconnected
    case skippedDuplicate
    case writeFailed
    case readbackMismatch(String)
}

extension ScooterBLEActor {
    @discardableResult
    func ensureFreshZeroSpeed(expectedSession: UUID) async -> Bool {
        if hasFreshZeroSpeed { return true }
        guard isRiding != true, latest.isScooterAwake.live != false else { return false }
        let speed = await read(.speedMPH, session: expectedSession, fast: false, allowStandbyProbe: true)
        guard session == expectedSession else { return false }
        latest.speedMPH = speed
        if let mph = speed.live {
            latest.isScooterAwake = .measured(true, at: Date())
            setRiding(mph != 0)
        }
        return hasFreshZeroSpeed
    }

    func setRideMode(
        _ target: E3Gear,
        pairedEffect: AmbientEffect? = nil,
        readbackDelay: Duration = .milliseconds(350)
    ) async -> ControlWriteOutcome {
        guard let expectedSession = session, handshake.state == .ready else { return .blockedDisconnected }
        guard await ensureFreshZeroSpeed(expectedSession: expectedSession) else { return .blockedMovingOrStaleSpeed }
        guard !hasPendingWriteNR else { return .skippedDuplicate }
        let alreadyActive = (target == .walk && latest.walkMode?.live == true) ||
            (target.riding != nil && latest.rideMode.live == target.riding && latest.walkMode?.live != true)
        if alreadyActive { return .confirmed(target.displayLabel, at: Date()) }

        BLEDiagnosticStore.shared.update { $0.lastCommandCategory = "RideMode(\(target.displayLabel))" }

        // Handle Walk mode via documented wPedestrianMode (0x20:0x77) first.
        if target == .walk || latest.walkMode?.live == true {
            _ = await sendControllerWord(index: 0x77, value: target == .walk ? 1 : 0, expectedSession: expectedSession)
            try? await Task.sleep(for: readbackDelay)
            guard session == expectedSession else { return .blockedDisconnected }
            let check = await read(.gear, session: expectedSession, fast: false)
            if check.live == target {
                updateGearState(check)
                if let mode = target.riding, let pairedEffect, latest.ambient.enabled.live == true {
                    _ = await setAmbientEffect(pairedEffect, for: mode, readbackDelay: readbackDelay)
                }
                BLEDiagnosticStore.shared.update { $0.lastCommandOutcome = "Confirmed \(target.displayLabel)" }
                return .confirmed(target.displayLabel, at: Date())
            }
        }

        if target != .walk {
            if let outcome = await sendControllerWord(index: 0x75, value: target.rawValue, expectedSession: expectedSession) {
                return outcome
            }
            try? await Task.sleep(for: readbackDelay)
            guard session == expectedSession else { return .blockedDisconnected }
            var readback = await read(.gear, session: expectedSession, fast: false)
            if readback.live != target {
                guard session == expectedSession, await ensureFreshZeroSpeed(expectedSession: expectedSession)
                else { return .blockedMovingOrStaleSpeed }
                await sendControllerWriteAck(index: 0x75, value: target.rawValue)
                try? await Task.sleep(for: readbackDelay)
                guard session == expectedSession else { return .blockedDisconnected }
                readback = await read(.gear, session: expectedSession, fast: false)
            }
            if let gear = readback.live {
                updateGearState(readback)
                BLEDiagnosticStore.shared.update { $0.lastModeRead = gear.displayLabel }
                if gear == target {
                    if let mode = gear.riding, let pairedEffect, latest.ambient.enabled.live == true {
                        _ = await setAmbientEffect(pairedEffect, for: mode, readbackDelay: readbackDelay)
                    }
                    BLEDiagnosticStore.shared.update { $0.lastCommandOutcome = "Confirmed \(gear.displayLabel)" }
                    return .confirmed(gear.displayLabel, at: Date())
                }
                BLEDiagnosticStore.shared.update { $0.lastCommandOutcome = "Readback stayed \(gear.displayLabel)" }
                return .readbackMismatch("Your E3 Pro switches Eco, Drive, and Sport from the handlebar button (double-press).")
            }
        }
        BLEDiagnosticStore.shared.update { $0.lastCommandOutcome = "Unconfirmed" }
        return .readbackMismatch("Scooter did not confirm mode change.")
    }

    func setAmbientEnabled(
        _ enabled: Bool,
        readbackDelay: Duration = .milliseconds(80)
    ) async -> ControlWriteOutcome {
        guard let expectedSession = session, handshake.state == .ready else { return .blockedDisconnected }
        guard await ensureFreshZeroSpeed(expectedSession: expectedSession) else { return .blockedMovingOrStaleSpeed }
        guard !hasPendingWriteNR else { return .skippedDuplicate }
        if latest.ambient.enabled.live == enabled {
            return .confirmed(enabled ? "On" : "Off", at: Date())
        }
        guard reserveFlashWrite(0x8D) else {
            return .readbackMismatch("Wait a few seconds before changing deck lights again.")
        }
        if let failure = await sendControllerWord(index: 0x8D, value: enabled ? 1 : 0, expectedSession: expectedSession) {
            return failure
        }
        try? await Task.sleep(for: readbackDelay)
        guard session == expectedSession else { return .blockedDisconnected }
        let readback = await read(.ambientEnabled, session: expectedSession, fast: false, priority: true)
        guard session == expectedSession else { return .blockedDisconnected }
        latest.ambient.enabled = readback
        if readback.live == enabled { return .confirmed(enabled ? "On" : "Off", at: Date()) }
        guard let actual = readback.live else { return .readbackMismatch("Deck light change unconfirmed.") }
        return .readbackMismatch("Deck lights remained \(actual ? "on" : "off").")
    }

    func setTailLightMode(
        _ mode: TailLightMode,
        readbackDelay: Duration = .milliseconds(80)
    ) async -> ControlWriteOutcome {
        guard let expectedSession = session, handshake.state == .ready else { return .blockedDisconnected }
        guard await ensureFreshZeroSpeed(expectedSession: expectedSession) else { return .blockedMovingOrStaleSpeed }
        guard !hasPendingWriteNR else { return .skippedDuplicate }
        if latest.tailLightMode.live == mode { return .confirmed(mode.label, at: Date()) }
        guard reserveFlashWrite(0x7A) else {
            return .readbackMismatch("Wait a few seconds before changing the tail light again.")
        }
        if let failure = await sendControllerWord(index: 0x7A, value: mode.rawValue, expectedSession: expectedSession) {
            return failure
        }
        try? await Task.sleep(for: readbackDelay)
        guard session == expectedSession else { return .blockedDisconnected }
        let readback = await read(.tailLightMode, session: expectedSession, fast: false, priority: true)
        guard session == expectedSession else { return .blockedDisconnected }
        latest.tailLightMode = readback
        if readback.live == mode { return .confirmed(mode.label, at: Date()) }
        return .readbackMismatch("Tail light remained \(readback.live?.label ?? "unchanged").")
    }

    func setScooterLocked(
        _ locked: Bool,
        readbackDelay: Duration = .milliseconds(80)
    ) async -> ControlWriteOutcome {
        guard let expectedSession = session, handshake.state == .ready else { return .blockedDisconnected }
        let standby = latest.isScooterAwake.live == false && isRiding != true
        if !standby {
            guard await ensureFreshZeroSpeed(expectedSession: expectedSession) else { return .blockedMovingOrStaleSpeed }
        }
        guard !hasPendingWriteNR else { return .skippedDuplicate }

        BLEDiagnosticStore.shared.update { $0.lastCommandCategory = locked ? "Lock" : "Unlock" }
        let bleFrame = Frame(
            source: ScooterBLEConstants.app, destination: ScooterBLEConstants.ble,
            opcode: .writeNR, index: 0x1C, payload: Data([locked ? 1 : 0, 0x00])
        )
        let mcuFrame = Frame(
            source: ScooterBLEConstants.app, destination: ScooterBLEConstants.controller,
            opcode: .writeNR, index: locked ? 0x70 : 0x71, payload: Data([0x01])
        )
        do {
            try await enqueueWriteNR(standby ? bleFrame : mcuFrame)
        } catch AmbientDispatchError.movingOrStaleSpeed {
            return .blockedMovingOrStaleSpeed
        } catch {
            return session == expectedSession ? .writeFailed : .blockedDisconnected
        }
        try? await Task.sleep(for: readbackDelay)
        guard session == expectedSession else { return .blockedDisconnected }
        if await sampleLockCheck(expectedSession) == locked {
            BLEDiagnosticStore.shared.update { $0.lastCommandOutcome = "Confirmed \(locked ? "Locked" : "Unlocked")" }
            return .confirmed(locked ? "Locked" : "Unlocked", at: Date())
        }
        if !standby {
            try? await enqueueWriteNR(bleFrame)
            try? await Task.sleep(for: readbackDelay)
            guard session == expectedSession else { return .blockedDisconnected }
            if await sampleLockCheck(expectedSession) == locked {
                BLEDiagnosticStore.shared.update { $0.lastCommandOutcome = "Confirmed \(locked ? "Locked" : "Unlocked")" }
                return .confirmed(locked ? "Locked" : "Unlocked", at: Date())
            }
        }
        BLEDiagnosticStore.shared.update { $0.lastCommandOutcome = "Lock mismatch" }
        return .readbackMismatch("Lock change unconfirmed. Check the scooter before leaving.")
    }

    /// Short flash-wear throttle for on/off settings. Underglow effects keep their 30 s cooldown.
    private func reserveFlashWrite(_ register: UInt8) -> Bool {
        let instant = ContinuousClock.now
        if let last = flashWrites[register], instant < last + .seconds(3) { return false }
        flashWrites[register] = instant
        return true
    }

    private func updateGearState(_ readback: ProvenancedValue<E3Gear>) {
        guard let gear = readback.live else { return }
        latest.walkMode = readback.map { $0 == .walk }
        if let mode = gear.riding { latest.rideMode = readback.map { _ in mode } }
        else { latest.rideMode = .unavailable(reason: "Walk mode") }
    }

    func sendControllerWord(index: UInt8, value: UInt16, expectedSession: UUID) async -> ControlWriteOutcome? {
        let frame = Frame(
            source: ScooterBLEConstants.app, destination: ScooterBLEConstants.controller,
            opcode: .writeNR, index: index, payload: Data([UInt8(value & 0xFF), UInt8(value >> 8)])
        )
        do {
            try await enqueueWriteNR(frame)
            return nil
        } catch AmbientDispatchError.movingOrStaleSpeed {
            return .blockedMovingOrStaleSpeed
        } catch {
            return session == expectedSession ? .writeFailed : .blockedDisconnected
        }
    }

    func sendControllerWriteAck(index: UInt8, value: UInt16) async {
        let frame = Frame(
            source: ScooterBLEConstants.app, destination: ScooterBLEConstants.controller,
            opcode: .write, index: index, payload: Data([UInt8(value & 0xFF), UInt8(value >> 8)])
        )
        _ = try? await enqueue(frame)
    }

    private func sampleLockCheck(_ id: UUID) async -> Bool? {
        guard let val = await readBLEWord(index: 0x1C, session: id), val <= 1 else { return nil }
        latest.isLocked = .measured(val == 1, at: Date())
        return val == 1
    }
}

extension E3Gear {
    var displayLabel: String {
        switch self {
        case .walk: "Walk"
        case .eco: "Eco"
        case .drive: "Drive"
        case .sport: "Sport"
        }
    }
}
