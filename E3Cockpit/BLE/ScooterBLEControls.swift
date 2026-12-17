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
    func setRideMode(
        _ target: E3Gear,
        readbackDelay: Duration = .milliseconds(350)
    ) async -> ControlWriteOutcome {
        guard let expectedSession = session, handshake.state == .ready else { return .blockedDisconnected }
        guard hasFreshZeroSpeed else { return .blockedMovingOrStaleSpeed }
        guard !hasPendingWriteNR else { return .skippedDuplicate }

        if let outcome = await sendControllerWord(
            index: 0x75, value: target.rawValue, expectedSession: expectedSession
        ) {
            return outcome
        }
        try? await Task.sleep(for: readbackDelay)
        guard session == expectedSession else { return .blockedDisconnected }
        var readback = await read(.gear, session: expectedSession, fast: false)
        if readback.live != target && (target == .walk || latest.walkMode?.live == true) {
            let walkVal: UInt16 = target == .walk ? 1 : 0
            _ = await sendControllerWord(index: 0x77, value: walkVal, expectedSession: expectedSession)
            try? await Task.sleep(for: readbackDelay)
            guard session == expectedSession else { return .blockedDisconnected }
            readback = await read(.gear, session: expectedSession, fast: false)
        }
        if let gear = readback.live {
            latest.walkMode = readback.map { $0 == .walk }
            if let mode = gear.riding { latest.rideMode = readback.map { _ in mode } }
            if gear == target { return .confirmed(gear.displayLabel, at: Date()) }
            return .readbackMismatch("Scooter stayed in \(gear.displayLabel) mode.")
        }
        return .readbackMismatch("Scooter did not confirm mode change.")
    }

    func setAmbientEnabled(
        _ enabled: Bool,
        readbackDelay: Duration = .milliseconds(350)
    ) async -> ControlWriteOutcome {
        guard let expectedSession = session, handshake.state == .ready else { return .blockedDisconnected }
        guard hasFreshZeroSpeed else { return .blockedMovingOrStaleSpeed }
        guard !hasPendingWriteNR else { return .skippedDuplicate }
        if latest.ambient.enabled.live == enabled {
            return .confirmed(enabled ? "On" : "Off", at: Date())
        }
        if let failure = await sendControllerWord(
            index: 0x8D, value: enabled ? 1 : 0, expectedSession: expectedSession
        ) {
            return failure
        }
        try? await Task.sleep(for: readbackDelay)
        guard session == expectedSession else { return .blockedDisconnected }
        let readback = await read(.ambientEnabled, session: expectedSession, fast: false)
        latest.ambient.enabled = readback
        if readback.live == enabled { return .confirmed(enabled ? "On" : "Off", at: Date()) }
        return .readbackMismatch("Ambient lights remained \(readback.live == true ? "On" : "Off").")
    }

    func setTailLightMode(
        _ mode: TailLightMode,
        readbackDelay: Duration = .milliseconds(350)
    ) async -> ControlWriteOutcome {
        guard let expectedSession = session, handshake.state == .ready else { return .blockedDisconnected }
        guard hasFreshZeroSpeed else { return .blockedMovingOrStaleSpeed }
        guard !hasPendingWriteNR else { return .skippedDuplicate }
        if latest.tailLightMode.live == mode { return .confirmed(mode.label, at: Date()) }
        if let failure = await sendControllerWord(
            index: 0x7A, value: mode.rawValue, expectedSession: expectedSession
        ) {
            return failure
        }
        try? await Task.sleep(for: readbackDelay)
        guard session == expectedSession else { return .blockedDisconnected }
        let readback = await read(.tailLightMode, session: expectedSession, fast: false)
        latest.tailLightMode = readback
        if readback.live == mode { return .confirmed(mode.label, at: Date()) }
        return .readbackMismatch("Tail light remained \(readback.live?.label ?? "unchanged").")
    }

    func setScooterLocked(
        _ locked: Bool,
        readbackDelay: Duration = .milliseconds(350)
    ) async -> ControlWriteOutcome {
        guard let expectedSession = session, handshake.state == .ready else { return .blockedDisconnected }
        let standby = latest.isScooterAwake.live == false && isRiding != true
        guard hasFreshZeroSpeed || standby else { return .blockedMovingOrStaleSpeed }
        guard !hasPendingWriteNR else { return .skippedDuplicate }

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
            if !standby { try? await enqueueWriteNR(bleFrame) }
        } catch AmbientDispatchError.movingOrStaleSpeed {
            return .blockedMovingOrStaleSpeed
        } catch {
            return session == expectedSession ? .writeFailed : .blockedDisconnected
        }
        try? await Task.sleep(for: readbackDelay)
        guard session == expectedSession else { return .blockedDisconnected }
        await sampleLockCheck(expectedSession)
        if latest.isLocked.live == locked {
            return .confirmed(locked ? "Locked" : "Unlocked", at: Date())
        }
        return .sent(locked ? "Lock sent" : "Unlock sent", at: Date())
    }

    func wakeScooter(readbackDelay: Duration = .milliseconds(600)) async -> ControlWriteOutcome {
        guard let expectedSession = session, handshake.state == .ready else { return .blockedDisconnected }
        guard isRiding != true else { return .blockedMovingOrStaleSpeed }
        let frame = Frame(
            source: ScooterBLEConstants.app, destination: ScooterBLEConstants.ble,
            opcode: .openAcc, index: 0x01, payload: Data()
        )
        do {
            _ = try await enqueue(frame)
        } catch AmbientDispatchError.movingOrStaleSpeed {
            return .blockedMovingOrStaleSpeed
        } catch {
            guard session == expectedSession else { return .blockedDisconnected }
            return .writeFailed
        }
        try? await Task.sleep(for: readbackDelay)
        guard session == expectedSession else { return .blockedDisconnected }
        let soc = await read(.socPercent, session: expectedSession, fast: false)
        if soc.live != nil {
            latest.stateOfChargePercent = soc
            latest.isScooterAwake = .measured(true, at: Date())
            return .confirmed("Scooter powered on", at: Date())
        }
        return .sent("Wake signal sent", at: Date())
    }

    func writeControllerSetting(index: UInt8, value: UInt16) async -> ControlWriteOutcome {
        guard let expectedSession = session, handshake.state == .ready else { return .blockedDisconnected }
        guard hasFreshZeroSpeed else { return .blockedMovingOrStaleSpeed }
        guard !hasPendingWriteNR else { return .skippedDuplicate }
        if let failure = await sendControllerWord(index: index, value: value, expectedSession: expectedSession) {
            return failure
        }
        return .sent("Updated", at: Date())
    }

    private func sendControllerWord(index: UInt8, value: UInt16, expectedSession: UUID) async -> ControlWriteOutcome? {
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

    private func sampleLockCheck(_ id: UUID) async {
        let req = Frame(source: ScooterBLEConstants.app, destination: ScooterBLEConstants.ble,
                        opcode: .read, index: 0x1C, payload: Data([2]))
        guard let opened = try? await enqueue(req), session == id,
              let frame = try? codec.parse(opened.plain), frame.payload.count >= 2 else { return }
        let val = word(frame.payload)
        if val == 0 || val == 1 { latest.isLocked = .measured(val == 1, at: Date()) }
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
