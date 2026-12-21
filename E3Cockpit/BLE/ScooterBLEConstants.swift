import Foundation

enum ScooterBLEConstants {
    static let service = "6e400001-0000-0000-006e-696e65626f74"
    static let tx = "6e400002-0000-0000-006e-696e65626f74"
    static let rx = "6e400004-0000-0000-006e-696e65626f74"
    static let app: UInt8 = 0x3E
    static let ble: UInt8 = 0x21
    static let controller: UInt8 = 0x20
    static let bms: UInt8 = 0x07

    static let sync0: UInt8 = 0x5A
    static let sync1: UInt8 = 0xA5
    static let maxPayloadLength = 251
    static let maxIncompleteWireBytes = 264
}

enum Opcode: UInt8, Sendable {
    case read = 0x01
    case write = 0x02
    case writeNR = 0x03
    case readACK = 0x04
    case writeACK = 0x05
    case notification = 0x21
    case bmsSysTime = 0x2B
    case preComm = 0x5B
    case setPwd = 0x5C
    case auth = 0x5D
    case openAcc = 0x6A
}
