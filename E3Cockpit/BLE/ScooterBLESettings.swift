import Foundation

struct ScooterControllerSettings: Equatable, Sendable {
    var kickStartMPH: Double?
    var tractionControl: Bool?
    var recoveryLevel: String?
}

extension ScooterBLEActor {
    func powerOffScooter(readbackDelay: Duration = .milliseconds(500)) async -> ControlWriteOutcome {
        guard let expectedSession = session, handshake.state == .ready else { return .blockedDisconnected }
        guard await ensureFreshZeroSpeed(expectedSession: expectedSession) else { return .blockedMovingOrStaleSpeed }
        guard !hasPendingWriteNR else { return .skippedDuplicate }

        if let failure = await sendControllerWord(index: 0x79, value: 1, expectedSession: expectedSession) {
            return failure
        }
        try? await Task.sleep(for: readbackDelay)
        guard session == expectedSession else { return .blockedDisconnected }
        if await sampleStandby(expectedSession) == false {
            return .confirmed("Scooter powered off", at: Date())
        }

        guard await ensureFreshZeroSpeed(expectedSession: expectedSession) else {
            return .readbackMismatch("Power change unconfirmed. Check the scooter display.")
        }
        await sendControllerWriteAck(index: 0x79, value: 1)
        try? await Task.sleep(for: readbackDelay)
        guard session == expectedSession else { return .blockedDisconnected }
        if await sampleStandby(expectedSession) == false {
            return .confirmed("Scooter powered off", at: Date())
        }
        return .readbackMismatch("Scooter stayed on — hold the handlebar power button to turn off.")
    }

    func writeControllerSetting(
        index: UInt8,
        value: UInt16,
        readbackDelay: Duration = .milliseconds(250)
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
