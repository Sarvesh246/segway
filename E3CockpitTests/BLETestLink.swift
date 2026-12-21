import Foundation
@testable import E3Cockpit

@MainActor final class BLETestLink: BackgroundGATTLink {
    let events: AsyncStream<(UUID, LinkEvent)>
    private let stream: AsyncStream<(UUID, LinkEvent)>.Continuation
    private let crypto = DefaultEncryption2Crypto()
    private let codec = DefaultNinebotFrameCodec()
    private var assembler = FrameAssembler()
    private var challenge = Data()
    private var lastTX: UInt16 = 0
    private var lastRX: UInt16 = 0
    private var pendingReply: Frame?
    private var repairPreAuth = false
    private var password = Data(0x10..<0x20)
    var current: UUID?
    var useSharedCounter = false
    var dropNextRead = false
    var payloads: [UInt8: Data] = [:]
    var boardPayloads: [UInt16: Data] = [:]
    var holdReplies = false
    var holdReady = false
    var holdClose = false
    var ignoreNextWriteNR = false
    var acknowledgeWrites = true
    var withResponse = true
    var canWrite = true
    var fixedChallenge: Data?
    var expectRepairOnNextConnection = false
    var silentBoards: Set<UInt8> = []
    var openAccWakesPayload: Data?
    private(set) var rejectedWrites = 0
    private(set) var failure: (any Error)?
    private(set) var connections: [UUID] = []
    private(set) var disconnects: [UUID] = []
    private(set) var frames: [Frame] = []
    private(set) var writeNRFrames: [Frame] = []
    private(set) var counters: [UInt16] = []
    private(set) var chunkSizes: [Int] = []
    private(set) var rssiPausedCount = 0
    private(set) var rssiResumedCount = 0
    private(set) var pendingBackgroundConnects: [UUID] = []

    init() { (events, stream) = AsyncStream.makeStream() }

    func connect(device: UUID, session: UUID) {
        connections.append(session)
        current = session
        assembler.reset()
        lastTX = 0
        lastRX = 0
        pendingReply = nil
        repairPreAuth = expectRepairOnNextConnection
        expectRepairOnNextConnection = false
        challenge = fixedChallenge ?? Data(repeating: UInt8(connections.count), count: 16)
        if !holdReady { emit(.ready(maxWriteBytes: 5, withResponse: withResponse), for: session) }
    }

    func disconnect(session: UUID) {
        disconnects.append(session)
        if current == session { current = nil }
        if !holdClose { emit(.closed, for: session) }
    }

    func pauseRSSIPoll() { rssiPausedCount += 1 }
    func resumeRSSIPoll() { rssiResumedCount += 1 }
    func queuePendingBackgroundConnect(device: UUID) { pendingBackgroundConnects.append(device) }

    func write(_ chunk: Data, session: UUID) -> Bool {
        guard current == session else { return false }
        if !withResponse, !canWrite { rejectedWrites += 1; return false }
        chunkSizes.append(chunk.count)
        do {
            for wire in try assembler.append(chunk) { try handle(wire, session: session) }
        } catch {
            failure = error
            emit(.failed(.gatt(1)), for: session)
        }
        // RX is deliberately emitted before the last fragment's ACK.
        if withResponse, acknowledgeWrites { emit(.wrote, for: session) }
        return true
    }

    func emit(_ event: LinkEvent, for id: UUID) { stream.yield((id, event)) }

    func finishEvents() { stream.finish() }

    func flushReply() throws {
        guard let session = current, let reply = pendingReply else { throw BLEError.notReady }
        pendingReply = nil
        try send(reply, session: session)
    }

    func sendWrongLengthRead() throws {
        guard let session = current, let reply = pendingReply else { throw BLEError.notReady }
        let invalid = Frame(source: reply.source, destination: reply.destination, opcode: reply.opcode,
                            index: reply.index, payload: Data())
        try send(invalid, session: session)
    }

    private func handle(_ wire: Data, session: UUID) throws {
        let legacy = lastTX == 0 && wire.suffix(2) == Data([0, 0])
        let opened = try crypto.open(wire, using: context(legacy: legacy), lastRX: lastTX)
        let request = try codec.parse(opened.plain)
        lastTX = opened.counter
        counters.append(opened.counter)
        frames.append(request)
        switch request.opcode {
        case .preComm: try send(BLETestData.preComm(challenge), session: session)
        case .setPwd:
            guard repairPreAuth, request.payload.count == 16 else { throw FrameError.unexpectedReply }
            try send(BLETestData.reply(.setPwd, index: 1), session: session)
            password = request.payload
            repairPreAuth = false
        case .auth: try send(BLETestData.reply(.auth, index: 1), session: session)
        case .read:
            guard pendingReply == nil, let length = request.payload.first else { throw FrameError.unexpectedReply }
            if silentBoards.contains(request.destination) { return }
            if dropNextRead {
                dropNextRead = false
                try send(Frame(source: 0x21, destination: 0x3E, opcode: .notification,
                               index: 0, payload: Data(repeating: 0, count: 4)), session: session)
                return
            }
            let key = (UInt16(request.destination) << 8) | UInt16(request.index)
            let replyPayload = boardPayloads[key] ?? payloads[request.index] ?? Data(repeating: 7, count: Int(length))
            pendingReply = Frame(source: request.destination, destination: request.source, opcode: .readACK,
                                 index: request.index, payload: replyPayload)
            if !holdReplies { try flushReply() }
        case .bmsSysTime:
            writeNRFrames.append(request)
        case .writeNR:
            writeNRFrames.append(request)
            if ignoreNextWriteNR {
                ignoreNextWriteNR = false
            } else if (request.destination == ScooterBLEConstants.controller || request.destination == ScooterBLEConstants.ble),
                      request.payload.count == 2 {
                let key = (UInt16(request.destination) << 8) | UInt16(request.index)
                boardPayloads[key] = request.payload
                payloads[request.index] = request.payload
                if request.destination == ScooterBLEConstants.controller && request.index == 0x77 && request.payload == Data([1, 0]) {
                    boardPayloads[0x2075] = Data([0, 0])
                }
                if request.destination == ScooterBLEConstants.controller && request.index == 0x79 && request.payload == Data([1, 0]) {
                    silentBoards.insert(ScooterBLEConstants.controller)
                    boardPayloads[0x214D] = Data([0, 0])
                }
            }
        case .write:
            try send(Frame(source: request.destination, destination: request.source, opcode: .writeACK,
                           index: request.index, payload: Data([request.index])), session: session)
        case .openAcc:
            boardPayloads[0x214D] = Data([1, 0])
            silentBoards.remove(ScooterBLEConstants.controller)
            if let wakeSoC = openAccWakesPayload {
                boardPayloads[0x20B4] = wakeSoC
            }
            try send(Frame(source: request.destination, destination: request.source, opcode: .openAcc,
                           index: request.index, payload: Data()), session: session)
        default: throw FrameError.unexpectedReply
        }
    }

    private func context(legacy: Bool) throws -> CipherContext {
        let pairing = BLETestData.pairing
        if legacy { return .preComm(name: pairing.name) }
        let keyInput = repairPreAuth ? pairing.name : password
        return try .sn(key: crypto.deriveKey(keyInput, challenge), challenge: challenge)
    }

    private func send(_ reply: Frame, session: UUID) throws {
        let legacy = reply.opcode == .preComm
        if !legacy { lastRX = (useSharedCounter ? max(lastTX, lastRX) : lastRX) + 1 }
        let wire = try crypto.seal(codec.build(reply), using: context(legacy: legacy), counter: legacy ? 0 : lastRX)
        for chunk in try codec.fragments(wire, maxWriteBytes: 4) { emit(.received(chunk), for: session) }
    }
}
