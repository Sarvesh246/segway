import Foundation

enum RegisterError: Error, Sendable, Equatable {
    case unverified
    case duplicate
    case invalidAddress
    case length
    case invalidValue
}

struct RegisterRow: Decodable, Sendable, Equatable {
    let metric: String
    let address: String
    let access: String
    let provenance: String
    let board: UInt8
    let register: UInt8
    let length: UInt8
    let verification: Verification

    struct Verification: Decodable, Sendable, Equatable {
        let method: String
        let observed: String
        let before_hex: String
        let after_hex: String
    }
}

struct RegisterAddress: Sendable, Equatable {
    let board: UInt8
    let register: UInt8
    let length: UInt8
}

struct RegisterKey<T: Sendable>: Sendable {
    fileprivate let metric: String
    fileprivate let expected: RegisterAddress?
    fileprivate let decodePayload: @Sendable (Data) throws -> T

    init(
        metric: String,
        expected: RegisterAddress? = nil,
        decodePayload: @escaping @Sendable (Data) throws -> T = { _ in throw RegisterError.unverified }
    ) {
        self.metric = metric
        self.expected = expected
        self.decodePayload = decodePayload
    }
}

extension RegisterKey where T == Bool {
    static var locked: Self { Self(metric: "lock") }
}

extension RegisterKey where T == Int {
    static var cycles: Self {
        Self(metric: "charge_cycles", expected: .init(board: 7, register: 0x59, length: 2)) {
            Int(word($0))
        }
    }
}

extension RegisterKey where T == [Double] {
    static var cellsVolts: Self {
        Self(metric: "cell_group_voltages", expected: .init(board: 7, register: 0xA0, length: 26)) { bytes in
            var cells = [Double]()
            for offset in stride(from: 0, to: bytes.count, by: 2) {
                let millivolts = word(bytes.dropFirst(offset))
                if millivolts == 0 && offset >= 20 { continue }
                guard cells.count < 10, (1500...5000).contains(millivolts) else { throw RegisterError.invalidValue }
                cells.append(Double(millivolts) / 1000)
            }
            guard cells.count == 10 else { throw RegisterError.invalidValue }
            return cells
        }
    }
}

extension RegisterKey where T == String {
    static var serial: Self { Self(metric: "serial") }
    static var firmware: Self { Self(metric: "firmware") }
}

struct RegisterMap: Sendable {
    private struct Document: Decodable {
        let status: String
        let registers: [RegisterRow]
    }

    private let byMetric: [String: [RegisterRow]]

    static func bundled() throws -> RegisterMap {
        guard let url = Bundle.main.url(forResource: "e3pro_registers", withExtension: "json") else {
            throw RegisterError.unverified
        }
        return try RegisterMap(json: Data(contentsOf: url))
    }

    static let unverifiedEmpty = RegisterMap(rows: [:])

    private init(rows: [String: [RegisterRow]]) {
        self.byMetric = rows
    }

    init(json: Data) throws {
        let doc = try JSONDecoder().decode(Document.self, from: json)
        guard doc.status == "verified" || doc.status == "partially-verified" else {
            throw RegisterError.unverified
        }

        var metrics: [String: [RegisterRow]] = [:]
        var addresses: Set<UInt16> = []

        for row in doc.registers {
            guard row.access == "read" || row.access == "read-write", row.provenance == "measured" else {
                throw RegisterError.unverified
            }
            guard row.length >= 1, Int(row.length) <= ScooterBLEConstants.maxPayloadLength else {
                throw RegisterError.length
            }
            let expectedAddr = String(format: "0x%02X%02X", row.board, row.register)
            guard row.address.caseInsensitiveCompare(expectedAddr) == .orderedSame else {
                throw RegisterError.invalidAddress
            }
            let v = row.verification
            let diff = v.method == "owner-confirmed-single-variable-diff" &&
                v.before_hex.caseInsensitiveCompare(v.after_hex) != .orderedSame
            let reference = v.method == "hardware-reference" &&
                E3Reference.matches(row) && v.before_hex == v.after_hex
            guard diff || reference,
                  !v.observed.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  Self.isValidHex(v.before_hex, byteCount: Int(row.length)),
                  Self.isValidHex(v.after_hex, byteCount: Int(row.length)) else {
                throw RegisterError.unverified
            }
            let rawAddress = (UInt16(row.board) << 8) | UInt16(row.register)
            guard addresses.insert(rawAddress).inserted else {
                throw RegisterError.duplicate
            }
            metrics[row.metric, default: []].append(row)
        }
        self.byMetric = metrics
    }

    func resolve<T: Sendable>(_ key: RegisterKey<T>) throws -> RegisterRow {
        guard let rows = byMetric[key.metric], let expected = key.expected else {
            throw RegisterError.unverified
        }
        guard let row = rows.first(where: { $0.board == expected.board && $0.register == expected.register }) else {
            throw RegisterError.invalidAddress
        }
        guard row.length == expected.length else {
            throw RegisterError.length
        }
        return row
    }

    func decode<T: Sendable>(
        _ key: RegisterKey<T>,
        row: RegisterRow,
        payload: Data,
        at: Date
    ) -> ProvenancedValue<T> {
        guard byMetric[key.metric]?.contains(row) == true,
              let expected = key.expected,
              row.board == expected.board,
              row.register == expected.register,
              row.length == expected.length,
              payload.count == Int(row.length) else {
            return .unavailable(reason: "Register mapping mismatch")
        }
        do {
            let decoded = try key.decodePayload(payload)
            return .measured(decoded, at: at)
        } catch {
            return .unavailable(reason: "Invalid register payload")
        }
    }

    private static func isValidHex(_ hex: String, byteCount: Int) -> Bool {
        guard hex.count == byteCount * 2 else { return false }
        return hex.unicodeScalars.allSatisfy {
            (48...57).contains($0.value) || (65...70).contains($0.value) || (97...102).contains($0.value)
        }
    }
}
