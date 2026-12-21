import Foundation
enum HandshakeState: Sendable, Equatable {
    case idle
    case awaitingPreComm
    case awaitingSetPwd
    case awaitingAuth
    case ready
    case failed
}
enum HandshakeError: Error, Sendable, Equatable {
    case invalidState
    case identityMismatch
    case missingPairing
    case denied
    case pending
    case rejected
    case authenticationDenied
    case invalidCredential
}
struct Pairing: Sendable, Equatable {
    let name: Data
    let serial: Data
    let password: Data?
}

struct HandshakeManager: Sendable {
    private(set) var state: HandshakeState = .idle
    private(set) var lastRX: UInt16 = 0
    private(set) var lastTX: UInt16 = 0

    private let crypto: any Encryption2Crypto
    private var pairing: Pairing?
    private var challenge: Data?
    private var remoteSerial: Data?
    private var activePassword: Data?
    private var repairReplacement: Data?
    private var phaseTXReserved = false

    init() {
        self.crypto = DefaultEncryption2Crypto()
    }

    mutating func begin(_ pairing: Pairing) throws -> Frame {
        guard state == .idle else { throw HandshakeError.invalidState }
        guard !pairing.name.isEmpty, pairing.serial.count == 14 else {
            throw HandshakeError.invalidCredential
        }
        if let pwd = pairing.password, pwd.count != 16 {
            throw HandshakeError.invalidCredential
        }
        reset()
        self.pairing = pairing
        self.phaseTXReserved = false
        self.state = .awaitingPreComm
        return makeRequest(opcode: .preComm, payload: Data())
    }

    mutating func beginRepair(_ pairing: Pairing, replacement: Data, forceRepairConfirmation: Bool) throws -> Frame {
        guard state == .idle else { throw HandshakeError.invalidState }
        guard forceRepairConfirmation else { throw HandshakeError.denied }
        guard !pairing.name.isEmpty, pairing.serial.count == 14, replacement.count == 16 else {
            throw HandshakeError.invalidCredential
        }
        reset()
        self.pairing = pairing
        self.repairReplacement = replacement
        self.phaseTXReserved = false
        self.state = .awaitingPreComm
        return makeRequest(opcode: .preComm, payload: Data())
    }

    mutating func accept(_ reply: Frame, counter: UInt16) throws -> Frame? {
        guard reply.source == ScooterBLEConstants.ble,
              reply.destination == ScooterBLEConstants.app else {
            fail()
            throw HandshakeError.rejected
        }

        switch state {
        case .awaitingPreComm:
            guard reply.opcode == .preComm, counter == 0, reply.payload.count >= 30,
                  let expectedSerial = pairing?.serial else {
                fail()
                throw HandshakeError.rejected
            }
            let rxChallenge = Data(reply.payload.prefix(16))
            let rxSerial = Data(reply.payload.dropFirst(16).prefix(14))
            guard asciiCaseInsensitiveEquals(rxSerial, expectedSerial) else {
                fail()
                throw HandshakeError.identityMismatch
            }
            self.challenge = rxChallenge
            self.remoteSerial = rxSerial
            self.lastTX = 1
            self.lastRX = 0
            self.phaseTXReserved = false

            if let replacement = repairReplacement {
                self.repairReplacement = nil
                self.activePassword = replacement
                self.state = .awaitingSetPwd
                return makeRequest(opcode: .setPwd, payload: replacement)
            }

            guard reply.index != 0,
                  let password = pairing?.password,
                  password.count == 16 else {
                fail()
                throw HandshakeError.missingPairing
            }
            self.activePassword = password
            self.state = .awaitingAuth
            return makeRequest(opcode: .auth, payload: rxSerial)

        case .awaitingSetPwd:
            guard reply.opcode == .setPwd, counter > lastRX else {
                fail()
                throw HandshakeError.rejected
            }
            if reply.index == 0x00 {
                fail()
                throw HandshakeError.pending
            }
            guard reply.index == 0x01, let rxSerial = remoteSerial else {
                fail()
                throw HandshakeError.rejected
            }
            lastRX = counter
            phaseTXReserved = false
            state = .awaitingAuth
            return makeRequest(opcode: .auth, payload: rxSerial)

        case .awaitingAuth:
            guard reply.opcode == .auth, counter > lastRX else {
                fail()
                throw HandshakeError.rejected
            }
            guard reply.index == 0x01 else {
                fail()
                throw HandshakeError.authenticationDenied
            }
            lastRX = counter
            phaseTXReserved = false
            state = .ready
            return nil

        case .idle, .ready, .failed:
            throw HandshakeError.invalidState
        }
    }

    mutating func reserveTX(for frame: Frame) throws -> UInt16 {
        switch (state, frame.opcode) {
        case (.awaitingPreComm, .preComm):
            guard !phaseTXReserved, frame == makeRequest(opcode: .preComm, payload: Data()) else {
                throw HandshakeError.invalidState
            }
            phaseTXReserved = true
            return 0
        case (.awaitingSetPwd, .setPwd):
            guard !phaseTXReserved, lastTX == 1, let activePassword,
                  frame == makeRequest(opcode: .setPwd, payload: activePassword) else {
                throw HandshakeError.invalidState
            }
            phaseTXReserved = true
        case (.awaitingAuth, .auth):
            guard !phaseTXReserved, let remoteSerial,
                  frame == makeRequest(opcode: .auth, payload: remoteSerial) else {
                throw HandshakeError.invalidState
            }
            phaseTXReserved = true
        case (.ready, .read): break
        case (.ready, .write):
            guard frame.destination == ScooterBLEConstants.controller,
                  frame.index == 0x75 || frame.index == 0x79,
                  frame.isAllowedControlWrite else { throw HandshakeError.invalidState }
        case (.ready, .writeNR), (.ready, .openAcc), (.ready, .bmsSysTime):
            guard frame.isAllowedControlWrite else { throw HandshakeError.invalidState }
        default: throw HandshakeError.invalidState
        }
        guard lastTX < UInt16.max, lastRX < UInt16.max else {
            fail()
            throw CryptoError.exhausted
        }
        lastTX = (state == .ready ? max(lastTX, lastRX) : lastTX) + 1
        return lastTX
    }

    func context() throws -> CipherContext {
        switch state {
        case .awaitingPreComm:
            guard let name = pairing?.name else { throw HandshakeError.invalidState }
            return .preComm(name: name)
        case .awaitingSetPwd:
            guard let name = pairing?.name, let challenge else { throw HandshakeError.invalidState }
            let key = try crypto.deriveKey(name, challenge)
            return .sn(key: key, challenge: challenge)
        case .awaitingAuth, .ready:
            guard let pwd = activePassword, let challenge else { throw HandshakeError.invalidState }
            let key = try crypto.deriveKey(pwd, challenge)
            return .sn(key: key, challenge: challenge)
        case .idle, .failed:
            throw HandshakeError.invalidState
        }
    }

    mutating func commitReadRX(_ counter: UInt16) throws {
        guard state == .ready else { throw HandshakeError.invalidState }
        guard counter > lastRX else { throw CryptoError.replay }
        lastRX = counter
    }

    mutating func reset() {
        clearSecrets()
        phaseTXReserved = false
        lastTX = 0
        lastRX = 0
        state = .idle
    }

    private mutating func fail() {
        clearSecrets()
        phaseTXReserved = false
        state = .failed
    }

    private mutating func clearSecrets() {
        pairing = nil
        challenge = nil
        remoteSerial = nil
        activePassword = nil
        repairReplacement = nil
    }

    private func makeRequest(opcode: Opcode, payload: Data) -> Frame {
        Frame(source: ScooterBLEConstants.app, destination: ScooterBLEConstants.ble,
              opcode: opcode, index: 0x00, payload: payload)
    }

    private func asciiCaseInsensitiveEquals(_ lhs: Data, _ rhs: Data) -> Bool {
        guard lhs.count == rhs.count else { return false }
        for (a, b) in zip(lhs, rhs) {
            let la = (a >= 0x61 && a <= 0x7A) ? a - 32 : a
            let lb = (b >= 0x61 && b <= 0x7A) ? b - 32 : b
            if la != lb { return false }
        }
        return true
    }
}
