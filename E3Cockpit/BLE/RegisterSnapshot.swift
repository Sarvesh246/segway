import Foundation

/// Keys are `board << 8 | register`, so the same register on two boards never collides.
struct RegisterSnapshot: Equatable, Sendable {
    let capturedAt: Date
    let registers: [UInt16: Data]
    var failed: Set<UInt16> = []

    static func label(_ address: UInt16) -> String {
        address > 0xFF ? String(format: "%02X:%02X", address >> 8, address & 0xFF) : String(format: "0x%02X", address)
    }

    static func diff(before: RegisterSnapshot, after: RegisterSnapshot) -> [RegisterDiffRow] {
        // A read that failed on either side isn't evidence of a change.
        let keys = Set(before.registers.keys).union(after.registers.keys)
            .subtracting(before.failed).subtracting(after.failed).sorted()
        return keys.map { addr in
            RegisterDiffRow(
                address: addr,
                before: before.registers[addr] ?? Data(),
                after: after.registers[addr] ?? Data()
            )
        }
    }
}

struct RegisterDiffRow: Identifiable, Equatable, Sendable {
    let address: UInt16
    let before: Data, after: Data
    var id: UInt16 { address }
    var changed: Bool { before != after }
}

struct HardwareVectorRecord: Codable, Equatable, Sendable {
    let board: UInt8
    let register: UInt8
    let challengeHex: String
    let txCounter: UInt16
    let txNonceHex: String
    let plaintextTxHex: String
    let encryptedTxHex: String
    let txMacHex: String
    let rxCounter: UInt16
    let rxNonceHex: String
    let decryptedRxHex: String
    let encryptedRxHex: String
    let rxMacHex: String

    enum CodingKeys: String, CodingKey {
        case board, register
        case challengeHex = "challenge_hex"
        case txCounter = "tx_counter"
        case txNonceHex = "tx_nonce_hex"
        case plaintextTxHex = "plaintext_tx_hex"
        case encryptedTxHex = "encrypted_tx_hex"
        case txMacHex = "tx_mac_hex"
        case rxCounter = "rx_counter"
        case rxNonceHex = "rx_nonce_hex"
        case decryptedRxHex = "decrypted_rx_hex"
        case encryptedRxHex = "encrypted_rx_hex"
        case rxMacHex = "rx_mac_hex"
    }
}

struct HardwareVectorDocument: Codable, Equatable, Sendable {
    let status: String
    let schemaVersion: Int
    let frameGeneration: String
    let vectors: [HardwareVectorRecord]

    enum CodingKeys: String, CodingKey {
        case status
        case schemaVersion = "schema_version"
        case frameGeneration = "frame_generation"
        case vectors
    }
}

extension ScooterBLEActor {
    func captureRegisterSnapshot() async -> RegisterSnapshot? {
        guard let expected = session, handshake.state == .ready else { return nil }
        var captured: [UInt16: Data] = [:]
        var failed: Set<UInt16> = []
        let candidates: [(board: UInt8, reg: UInt8, len: UInt8)] = [
            (ScooterBLEConstants.ble, 0x4D, 2),
            (ScooterBLEConstants.ble, 0x1C, 2),
            (ScooterBLEConstants.controller, 0xB4, 2),
            (ScooterBLEConstants.controller, 0xB5, 2),
            (ScooterBLEConstants.controller, 0x75, 2),
            (ScooterBLEConstants.controller, 0x76, 2),
            (ScooterBLEConstants.controller, 0x7A, 2),
            (ScooterBLEConstants.controller, 0x7F, 2),
            (ScooterBLEConstants.controller, 0x8A, 2),
            (ScooterBLEConstants.controller, 0x8B, 2),
            (ScooterBLEConstants.controller, 0x8C, 2),
            (ScooterBLEConstants.controller, 0x8D, 2),
            (ScooterBLEConstants.controller, 0xF3, 2),
            (0x07, 0x31, 2),
            (0x07, 0x33, 2),
            (0x07, 0x34, 2)
        ]
        for item in candidates {
            guard session == expected else { break }
            let frame = Frame(
                source: ScooterBLEConstants.app,
                destination: item.board,
                opcode: .read,
                index: item.reg,
                payload: Data([item.len])
            )
            let address = UInt16(item.board) << 8 | UInt16(item.reg)
            if let opened = try? await enqueue(frame, probe: true),
               let parsed = try? codec.parse(opened.plain) {
                captured[address] = parsed.payload
            } else {
                failed.insert(address)
            }
        }
        // Keep the frame captured alongside this snapshot; later background polls won't replace it.
        heldVectorCapture = lastVectorCapture
        return RegisterSnapshot(capturedAt: .now, registers: captured, failed: failed)
    }

    func exportVectorJSON() -> Data? {
        guard let vector = heldVectorCapture ?? lastVectorCapture else { return nil }
        let doc = HardwareVectorDocument(
            status: "hardware-captured",
            schemaVersion: 2,
            frameGeneration: "gen2",
            vectors: [vector]
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try? encoder.encode(doc)
    }
}
