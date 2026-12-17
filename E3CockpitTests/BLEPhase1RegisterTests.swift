import Foundation
import XCTest
@testable import E3Cockpit

final class BLEPhase1RegisterTests: XCTestCase {
    func testSyntheticVoltageSignedCurrentSoCCellGroupsAndTemperatures() throws {
        // Synthetic schema and conversion rules exercise the map without enabling a hardware address.
        let map = try BLETestRegisters.map([
            ("voltage", 0x21, 2), ("current", 0x22, 2), ("soc", 0x23, 1),
            ("cell_group_voltages", 0x24, 4), ("temps", 0x25, 2), ("temps", 0x26, 2)
        ])
        let volts = BLETestRegisters.key("voltage", register: 0x21, length: 2) { Double(Self.word($0)) / 100 }
        let current = BLETestRegisters.key("current", register: 0x22, length: 2) { Self.signed($0) / 100 }
        let soc = BLETestRegisters.key("soc", register: 0x23, length: 1) {
            let value = $0[$0.startIndex]
            guard value <= 100 else { throw RegisterError.invalidValue }
            return Double(value)
        }
        let cells = BLETestRegisters.key("cell_group_voltages", register: 0x24, length: 4) {
            [Double(Self.word($0)) / 1000, Double(Self.word($0.dropFirst(2))) / 1000]
        }
        let battery = BLETestRegisters.key("temps", register: 0x25, length: 2) { Self.signed($0) / 10 }
        let controller = BLETestRegisters.key("temps", register: 0x26, length: 2) { Self.signed($0) / 10 }
        let receipt = Date(timeIntervalSince1970: 42)
        func decode<T>(_ key: RegisterKey<T>, _ bytes: [UInt8]) throws -> ProvenancedValue<T> {
            let row = try map.resolve(key)
            return map.decode(key, row: row, payload: (Data([0xFF]) + Data(bytes)).dropFirst(), at: receipt)
        }
        let voltageResult = try decode(volts, [0x34, 0x12])
        XCTAssertEqual(voltageResult.value, 46.60)
        XCTAssertEqual(voltageResult.provenance, .measured(receipt))
        XCTAssertEqual(try decode(current, [0xD2, 0x04]).value, 12.34)
        XCTAssertEqual(try decode(current, [0x2E, 0xFB]).value, -12.34)
        XCTAssertEqual(try decode(soc, [84]).value, 84)
        XCTAssertNil(try decode(soc, [101]).value)
        XCTAssertNil(try decode(volts, [0x34]).value)
        XCTAssertEqual(try decode(cells, [0x74, 0x0E, 0xA0, 0x0F]).value, [3.7, 4.0])
        XCTAssertEqual(try decode(battery, [0xCE, 0xFF]).value, -5.0)
        XCTAssertEqual(try decode(controller, [0xC3, 0x01]).value, 45.1)
        let wrongRow = try map.resolve(controller)
        XCTAssertNil(map.decode(battery, row: wrongRow, payload: Data([0, 0]), at: receipt).value)
        XCTAssertNil(RegisterMap.unverifiedEmpty.decode(controller, row: wrongRow, payload: Data([0, 0]), at: receipt).value)
    }

    func testUnverifiedHardwareKeysFailClosed() throws {
        let syntheticRows = try BLETestRegisters.map([
            ("voltage", 0x21, 2), ("current", 0x22, 2), ("soc", 0x23, 1),
            ("cell_group_voltages", 0x24, 4), ("temps", 0x25, 2)
        ])
        XCTAssertThrowsError(try syntheticRows.resolve(.voltage))
        XCTAssertThrowsError(try syntheticRows.resolve(.currentAmps))
        XCTAssertThrowsError(try syntheticRows.resolve(.socPercent))
        XCTAssertThrowsError(try syntheticRows.resolve(.cellsVolts))
        XCTAssertThrowsError(try syntheticRows.resolve(.batteryCelsius))
        XCTAssertThrowsError(try syntheticRows.resolve(.controllerCelsius))
    }

    private static func word(_ bytes: Data) -> UInt16 {
        UInt16(bytes[bytes.startIndex]) | (UInt16(bytes[bytes.startIndex + 1]) << 8)
    }

    private static func signed(_ bytes: Data) -> Double { Double(Int16(bitPattern: word(bytes))) }
}

enum BLETestRegisters {
    static func key<T: Sendable>(_ metric: String, register: UInt8, length: UInt8,
                                 decode: @escaping @Sendable (Data) throws -> T) -> RegisterKey<T> {
        RegisterKey(metric: metric, expected: RegisterAddress(board: 0x60, register: register, length: length),
                    decodePayload: decode)
    }

    static func map(_ fields: [(String, UInt8, Int)]) throws -> RegisterMap {
        let rows: [[String: Any]] = fields.map { metric, register, length in
            ["metric": metric, "address": String(format: "0x60%02X", register),
             "access": "read", "provenance": "measured", "board": 0x60, "register": register, "length": length,
             "verification": ["method": "owner-confirmed-single-variable-diff", "observed": "synthetic change",
                              "before_hex": String(repeating: "00", count: length),
                              "after_hex": String(repeating: "01", count: length)]]
        }
        return try RegisterMap(json: JSONSerialization.data(withJSONObject: ["status": "verified", "registers": rows]))
    }
}
