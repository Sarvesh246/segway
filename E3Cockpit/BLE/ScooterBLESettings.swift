import Foundation

struct ScooterControllerSettings: Equatable, Sendable {
    var kickStartMPH: Double?
    var tractionControl: Bool?
    var recoveryLevel: String?
}

extension ScooterBLEActor {
    func wakeScooter(readbackDelay: Duration = .milliseconds(150)) async -> ControlWriteOutcome {
        guard let expectedSession = session, handshake.state == .ready else { return .blockedDisconnected }
        guard isRiding != true else { return .blockedMovingOrStaleSpeed }
        if latest.isScooterAwake.live == true { return .confirmed("Scooter is already on", at: Date()) }
        BLEDiagnosticStore.shared.update { $0.lastCommandCategory = "Wake" }
        let frame = Frame(
            source: ScooterBLEConstants.app, destination: ScooterBLEConstants.ble,
            opcode: .openAcc, index: 0x01, payload: Data()
        )
        do {
            try await enqueueWriteNR(frame)
        } catch AmbientDispatchError.movingOrStaleSpeed {
            return .blockedMovingOrStaleSpeed
        } catch {
            guard session == expectedSession else { return .blockedDisconnected }
            return .writeFailed
        }
        try? await Task.sleep(for: readbackDelay)
        guard session == expectedSession else { return .blockedDisconnected }
        // Bound the whole wait; a silent controller must not freeze the controls.
        let deadline = ContinuousClock.now + .seconds(6)
        while ContinuousClock.now < deadline {
            if await reconcilePowerState(expectedSession) == true { break }
            guard session == expectedSession else { return .blockedDisconnected }
            try? await Task.sleep(for: .milliseconds(180))
        }
        guard latest.isScooterAwake.live == true else {
            BLEDiagnosticStore.shared.update { $0.lastCommandOutcome = "Wake unconfirmed" }
            return .readbackMismatch("Wake not confirmed. Press the scooter power button.")
        }
        BLEDiagnosticStore.shared.update { $0.lastCommandOutcome = "Confirmed awake" }
        if latest.stateOfChargePercent.live != nil {
            return .confirmed("Scooter powered on", at: Date())
        }
        let soc = await read(.socPercent, session: expectedSession, fast: false, priority: true)
        if soc.live != nil {
            latest.stateOfChargePercent = soc
            latest.isScooterAwake = .measured(true, at: Date())
            return .confirmed("Scooter powered on", at: Date())
        }
        return .sent("Power on reported. Waiting for the controller…", at: Date())
    }

    func powerOffScooter(readbackDelay: Duration = .milliseconds(200)) async -> ControlWriteOutcome {
        guard let expectedSession = session, handshake.state == .ready else { return .blockedDisconnected }
        guard await ensureFreshZeroSpeed(expectedSession: expectedSession) else { return .blockedMovingOrStaleSpeed }
        guard !hasPendingWriteNR else { return .skippedDuplicate }
        BLEDiagnosticStore.shared.update { $0.lastCommandCategory = "PowerOff" }

        if let failure = await sendControllerWord(index: 0x79, value: 1, expectedSession: expectedSession) {
            return failure
        }
        try? await Task.sleep(for: readbackDelay)
        guard session == expectedSession else {
            BLEDiagnosticStore.shared.update { $0.lastCommandOutcome = "Sent (scooter disconnected)" }
            return .sent("Power off sent — scooter disconnected.", at: Date())
        }
        if await reconcilePowerState(expectedSession) == false {
            BLEDiagnosticStore.shared.update { $0.lastCommandOutcome = "Confirmed standby" }
            return .confirmed("Scooter powered off", at: Date())
        }

        guard session == expectedSession else {
            return .sent("Power off sent — scooter disconnected.", at: Date())
        }
        guard await ensureFreshZeroSpeed(expectedSession: expectedSession) else {
            return .readbackMismatch("Power change unconfirmed. Check the scooter display.")
        }
        await sendControllerWriteAck(index: 0x79, value: 1)
        try? await Task.sleep(for: readbackDelay)
        guard session == expectedSession else {
            return .sent("Power off sent — scooter disconnected.", at: Date())
        }
        if await reconcilePowerState(expectedSession) == false {
            BLEDiagnosticStore.shared.update { $0.lastCommandOutcome = "Confirmed standby" }
            return .confirmed("Scooter powered off", at: Date())
        }
        BLEDiagnosticStore.shared.update { $0.lastCommandOutcome = "Stayed on" }
        return .readbackMismatch("Scooter stayed on — hold the handlebar power button to turn off.")
    }

    func writeControllerSetting(
        index: UInt8,
        value: UInt16,
        readbackDelay: Duration = .milliseconds(100)
    ) async -> ControlWriteOutcome {
        guard let expectedSession = session, handshake.state == .ready else { return .blockedDisconnected }
        guard await ensureFreshZeroSpeed(expectedSession: expectedSession) else { return .blockedMovingOrStaleSpeed }
        guard !hasPendingWriteNR else { return .skippedDuplicate }
        guard [UInt8(0x7F), 0x76, 0xF3].contains(index) else { return .writeFailed }
        if let failure = await sendControllerWord(index: index, value: value, expectedSession: expectedSession) {
            return failure
        }
        try? await Task.sleep(for: readbackDelay)
        guard session == expectedSession else { return .blockedDisconnected }
        if let observed = await readControllerWord(index: index, session: expectedSession) {
            if observed == value { return .confirmed("Saved", at: Date()) }
            return .readbackMismatch("Scooter did not confirm setting change.")
        }
        return .readbackMismatch("No confirmation. Check the scooter and try again.")
    }

    func readControllerSettings() async -> ScooterControllerSettings? {
        guard let expectedSession = session, handshake.state == .ready else { return nil }
        guard latest.isScooterAwake.live == true else { return nil }
        async let startRaw = readControllerWord(index: 0x7F, session: expectedSession)
        async let recRaw = readControllerWord(index: 0x76, session: expectedSession)
        async let tcsRaw = readControllerWord(index: 0xF3, session: expectedSession)
        let (s, r, t) = await (startRaw, recRaw, tcsRaw)
        let mph = s.map { max(1.0, min(5.0, (Double($0) / 1.609344 * 2).rounded() / 2)) }
        let recovery: String? = r.map { $0 == 0 ? "Low" : ($0 >= 2 ? "High" : "Medium") }
        let tcs: Bool? = t.map { $0 != 0 }
        return ScooterControllerSettings(kickStartMPH: mph, tractionControl: tcs, recoveryLevel: recovery)
    }

    func readControllerWord(index: UInt8, session id: UUID) async -> UInt16? {
        let req = Frame(source: ScooterBLEConstants.app, destination: ScooterBLEConstants.controller,
                        opcode: .read, index: index, payload: Data([2]))
        guard let opened = try? await enqueue(req), session == id,
              let frame = try? codec.parse(opened.plain), frame.payload.count >= 2 else { return nil }
        return word(frame.payload)
    }

    func readBLEWord(index: UInt8, session id: UUID) async -> UInt16? {
        let req = Frame(source: ScooterBLEConstants.app, destination: ScooterBLEConstants.ble,
                        opcode: .read, index: index, payload: Data([2]))
        guard let opened = try? await enqueue(req), session == id,
              let frame = try? codec.parse(opened.plain), frame.payload.count >= 2 else { return nil }
        return word(frame.payload)
    }
}
