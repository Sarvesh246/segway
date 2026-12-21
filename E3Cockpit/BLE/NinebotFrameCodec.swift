import Foundation

struct Frame: Sendable, Equatable {
    let source: UInt8
    let destination: UInt8
    let opcode: Opcode
    let index: UInt8
    let payload: Data

    func matchesReply(_ reply: Frame) -> Bool {
        guard reply.source == destination, reply.destination == source else { return false }
        switch opcode {
        case .read:
            return reply.opcode == .readACK && reply.index == index && reply.payload.count == Int(payload.first ?? 0)
        case .write:
            return reply.opcode == .writeACK && reply.index == index
        case .preComm, .setPwd, .auth: return reply.opcode == opcode
        case .openAcc: return reply.opcode == .openAcc || reply.opcode == .writeACK
        default: return false
        }
    }

    var isConfirmedDriveAmbientWrite: Bool {
        opcode == .writeNR &&
            source == ScooterBLEConstants.app &&
            destination == ScooterBLEConstants.controller &&
            index == 0x8B &&
            payload.count == 2 &&
            payload[payload.startIndex + 1] == 0x00 &&
            (1...3).contains(payload[payload.startIndex])
    }

    var isAmbientEffectWrite: Bool {
        opcode == .writeNR &&
            source == ScooterBLEConstants.app &&
            destination == ScooterBLEConstants.controller &&
            (0x8A...0x8C).contains(index) &&
            payload.count == 2 &&
            payload[payload.startIndex + 1] == 0x00 &&
            (1...3).contains(payload[payload.startIndex])
    }

    var isAllowedControlWrite: Bool {
        guard source == ScooterBLEConstants.app else { return false }
        if opcode == .openAcc {
            return destination == ScooterBLEConstants.ble && index == 0x01 && payload.isEmpty
        }
        if opcode == .bmsSysTime {
            return destination == ScooterBLEConstants.bms && index == 0x10 && payload.count == 4
        }
        guard opcode == .writeNR || opcode == .write else { return false }
        if destination == ScooterBLEConstants.ble {
            if index == 0x26, opcode == .writeNR {
                return payload.count == 4
            }
            return index == 0x1C && payload.count == 2 &&
                payload[payload.startIndex + 1] == 0x00 && payload[payload.startIndex] <= 1
        }
        guard destination == ScooterBLEConstants.controller else { return false }
        if index == 0x70 || index == 0x71 {
            return payload == Data([0x01]) || payload == Data([0x01, 0x00])
        }
        guard payload.count == 2, payload[payload.startIndex + 1] == 0x00 else { return false }
        let value = payload[payload.startIndex]
        switch index {
        case 0x75: return value <= 3
        case 0x76: return value <= 2
        case 0x77, 0x79, 0x7A, 0x8D, 0xF3: return value <= 1
        case 0x7F: return value <= 10
        case 0x8A, 0x8B, 0x8C: return (1...3).contains(value)
        default: return false
        }
    }
}

enum FrameError: Error, Sendable, Equatable {
    case sync
    case length
    case opcode(UInt8)
    case checksum
    case invalidWriteLimit
    case unexpectedReply
}

protocol NinebotFrameCodec: Sendable {
    func build(_ frame: Frame) throws -> Data
    func parse(_ plain: Data) throws -> Frame
    func validateWire(_ wire: Data) throws
    func checksum(_ body: Data) -> UInt16
    func fragments(_ wire: Data, maxWriteBytes: Int) throws -> [Data]
}

struct DefaultNinebotFrameCodec: NinebotFrameCodec, Sendable {
    func build(_ frame: Frame) throws -> Data {
        guard frame.payload.count <= ScooterBLEConstants.maxPayloadLength else {
            throw FrameError.length
        }
        var out = Data(capacity: frame.payload.count + 7)
        out.append(contentsOf: [
            ScooterBLEConstants.sync0,
            ScooterBLEConstants.sync1,
            UInt8(frame.payload.count),
            frame.source,
            frame.destination,
            frame.opcode.rawValue,
            frame.index
        ])
        out.append(frame.payload)
        return out
    }

    func parse(_ plain: Data) throws -> Frame {
        guard plain.count >= 7 else { throw FrameError.length }
        let s = plain.startIndex
        guard plain[s] == ScooterBLEConstants.sync0,
              plain[s + 1] == ScooterBLEConstants.sync1 else {
            throw FrameError.sync
        }
        let length = Int(plain[s + 2])
        guard length <= ScooterBLEConstants.maxPayloadLength,
              plain.count == length + 7 else {
            throw FrameError.length
        }
        let rawOpcode = plain[s + 5]
        guard let opcode = Opcode(rawValue: rawOpcode) else {
            throw FrameError.opcode(rawOpcode)
        }
        return Frame(
            source: plain[s + 3],
            destination: plain[s + 4],
            opcode: opcode,
            index: plain[s + 6],
            payload: Data(plain[(s + 7)..<(s + 7 + length)])
        )
    }

    func validateWire(_ wire: Data) throws {
        guard wire.count >= 13 else { throw FrameError.length }
        let s = wire.startIndex
        guard wire[s] == ScooterBLEConstants.sync0,
              wire[s + 1] == ScooterBLEConstants.sync1 else {
            throw FrameError.sync
        }
        let length = Int(wire[s + 2])
        guard length <= ScooterBLEConstants.maxPayloadLength,
              wire.count == length + 13 else {
            throw FrameError.length
        }
    }

    func checksum(_ body: Data) -> UInt16 {
        let sum = body.reduce(0) { $0 + Int($1) }
        return UInt16((~sum) & 0xFFFF)
    }

    func fragments(_ wire: Data, maxWriteBytes: Int) throws -> [Data] {
        guard maxWriteBytes > 0 else { throw FrameError.invalidWriteLimit }
        guard !wire.isEmpty else { throw FrameError.length }
        var result: [Data] = []
        var offset = wire.startIndex
        while offset < wire.endIndex {
            let end = offset + min(maxWriteBytes, wire.endIndex - offset)
            result.append(Data(wire[offset..<end]))
            offset = end
        }
        return result
    }
}

struct FrameAssembler: Sendable {
    private var buffer = Data()

    init() {}

    mutating func append(_ notification: Data) throws -> [Data] {
        if !notification.isEmpty {
            buffer.append(notification)
        }
        var wires: [Data] = []
        while buffer.count >= 2 {
            guard let syncStart = findSyncStart() else {
                if buffer.last == ScooterBLEConstants.sync0 {
                    buffer = Data([ScooterBLEConstants.sync0])
                } else {
                    buffer.removeAll(keepingCapacity: true)
                }
                break
            }
            if syncStart > 0 {
                buffer.removeFirst(syncStart)
            }
            guard buffer.count >= 3 else { break }
            let payloadLen = Int(buffer[buffer.startIndex + 2])
            if payloadLen > ScooterBLEConstants.maxPayloadLength {
                buffer.removeFirst(1)
                continue
            }
            let total = payloadLen + 13
            guard buffer.count >= total else { break }
            wires.append(Data(buffer.prefix(total)))
            buffer.removeFirst(total)
        }
        if buffer.count == 1 && buffer[buffer.startIndex] != ScooterBLEConstants.sync0 {
            buffer.removeAll(keepingCapacity: true)
        }
        if buffer.count > ScooterBLEConstants.maxIncompleteWireBytes {
            buffer = Data(buffer.suffix(ScooterBLEConstants.maxIncompleteWireBytes))
        }
        return wires
    }

    mutating func reset() {
        buffer.removeAll(keepingCapacity: false)
    }

    private func findSyncStart() -> Int? {
        let count = buffer.count
        guard count >= 2 else { return nil }
        let base = buffer.startIndex
        for i in 0..<(count - 1) {
            if buffer[base + i] == ScooterBLEConstants.sync0 &&
               buffer[base + i + 1] == ScooterBLEConstants.sync1 {
                return i
            }
        }
        return nil
    }
}
