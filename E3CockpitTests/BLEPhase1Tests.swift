import Foundation
import XCTest
@testable import E3Cockpit

final class BLEPhase1Tests: XCTestCase {
    private let crypto = DefaultEncryption2Crypto()
    private let codec = DefaultNinebotFrameCodec()

    func testCommonCryptoAES128ECB() throws {
        // FIPS 197, Appendix C.1.
        let key = try hex("000102030405060708090a0b0c0d0e0f")
        let plain = try hex("00112233445566778899aabbccddeeff")
        XCTAssertEqual(try crypto.encryptBlock(plain, key: key), try hex("69c4e0d86a7b0430d8cdb78070b4c55a"))
        XCTAssertThrowsError(try crypto.encryptBlock(plain.dropFirst(), key: key))
        XCTAssertThrowsError(try crypto.encryptBlock(plain, key: key.dropLast()))
    }

    func testEncryption2AgainstPinnedPythonReference() throws {
        // Phase 0 pinned Python reference, synthetic credentials and packets.
        let challenge = try hex("a0a1a2a3a4a5a6a7a8a9aaabacadaeaf")
        let pwd = try hex("101112131415161718191a1b1c1d1e1f")
        let key = try crypto.deriveKey(pwd, challenge)
        XCTAssertEqual(key, try hex("d1254e23cde6d2f5866e08c7347f7a10"))
        let context = CipherContext.sn(key: key, challenge: challenge)
        let vectors: [(UInt16, String, String, String)] = [
            (2, "5aa5013e07018c02", "5aa501851991128229c6ab250002", "978321fb"),
            (0x0102, "5aa502073e048cf410", "5aa50262c0c94165ddc88c391f0102", "34087e30"),
            (0x0203, "5aa50c073e04a0000102030405060708090a0b",
             "5aa50cf634829a93071cd561ed228f0af201e5058a82550203", "27fd92b0"),
            (0xabcd, "5aa521073e04a1000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f20",
             "5aa521f8f14ca5eaf31d569a81da13ba4dd1a5a1b832629121dbecba02416cbff9e452e4c2099a4b4ad1315fabcd",
             "023642d2")
        ]
        for (counter, plain, wire, mac) in vectors {
            let nonce = try crypto.nonce(counter: counter, challenge: challenge)
            if counter == 0xabcd { XCTAssertEqual(nonce, try hex("0000abcda0a1a2a3a4a5a6a700")) }
            try checkSN(plain: plain, wire: wire, mac: mac, nonce: nonce, counter: counter, context: context)
        }
        let legacy = CipherContext.preComm(name: Data("Fixture-E3".utf8))
        for (plainHex, wireHex) in [
            ("5aa5003e215b00", "5aa5001d74fc19000045ff0000"),
            ("5aa51e213e5b01a0a1a2a3a4a5a6a7a8a9aaabacadaeaf3031323334353637383941424344",
             "5aa51e026bfc182ace1a339dad7d2bb6fe1c4c8ff809b6ba5e8aa30d3dedbb266ef7a560110000b5f10000")
        ] {
            let plain = try hex(plainHex), wire = try hex(wireHex)
            XCTAssertEqual(try crypto.seal(plain, using: legacy, counter: 0), wire)
            XCTAssertEqual(try crypto.open(wire, using: legacy, lastRX: 0), Opened(plain: plain, counter: 0))
        }
    }

    func testHardwareTXAndRXParity() throws {
        let fixture = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "phase0_test_vectors", withExtension: "json"))
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let document = try decoder.decode(HardwareVectors.self, from: Data(contentsOf: fixture))
        if document.status == "awaiting-real-hardware-captures", document.vectors.isEmpty {
            throw XCTSkip("Phase 0 has no hardware captures")
        }
        XCTAssertEqual(document.status, "hardware-captured")
        XCTAssertEqual(document.schemaVersion, 2)
        XCTAssertEqual(document.frameGeneration, "gen2")
        XCTAssertFalse(document.vectors.isEmpty)
        let secret = try XCTUnwrap(ProcessInfo.processInfo.environment["E3_PHASE0_SESSION_KEY_HEX"],
                                  "Provide the private AES session key for this capture")
        let key = try hex(secret)
        guard key.count == 16 else { throw CryptoError.invalidSize }
        for row in document.vectors {
            let challenge = try hex(row.challengeHex)
            let context = CipherContext.sn(key: key, challenge: challenge)
            let txNonce = try hex(row.txNonceHex), rxNonce = try hex(row.rxNonceHex)
            XCTAssertEqual(try crypto.nonce(counter: row.txCounter, challenge: challenge), txNonce)
            XCTAssertEqual(try crypto.nonce(counter: row.rxCounter, challenge: challenge), rxNonce)
            try checkSN(plain: row.plaintextTxHex, wire: row.encryptedTxHex, mac: row.txMacHex,
                        nonce: txNonce, counter: row.txCounter, context: context)
            try checkSN(plain: row.decryptedRxHex, wire: row.encryptedRxHex, mac: row.rxMacHex,
                        nonce: rxNonce, counter: row.rxCounter, context: context)
            let request = try codec.parse(hex(row.plaintextTxHex)), reply = try codec.parse(hex(row.decryptedRxHex))
            XCTAssertTrue(request.matchesReply(reply))
            XCTAssertEqual(request.opcode, .read)
            XCTAssertEqual(request.destination, row.board)
            XCTAssertEqual(request.index, row.register)
        }
    }

    private func checkSN(plain: String, wire: String, mac: String, nonce: Data,
                         counter: UInt16, context: CipherContext) throws {
        guard case let .sn(key, _) = context else { throw CryptoError.wrongMode }
        let plaintext = try hex(plain), encrypted = try hex(wire)
        XCTAssertEqual(try crypto.mac(header: plaintext.prefix(3), body: plaintext.dropFirst(3),
                                      key: key, nonce: nonce), try hex(mac))
        XCTAssertEqual(try crypto.ctr(plaintext.dropFirst(3), key: key, nonce: nonce),
                       encrypted.dropFirst(3).dropLast(6))
        XCTAssertEqual(try crypto.seal(plaintext, using: context, counter: counter), encrypted)
        XCTAssertEqual(try crypto.open(encrypted, using: context, lastRX: counter - 1),
                       Opened(plain: plaintext, counter: counter))
        XCTAssertThrowsError(try crypto.open(encrypted, using: context, lastRX: counter)) {
            XCTAssertEqual($0 as? CryptoError, .replay)
        }
        var corrupt = encrypted
        corrupt[corrupt.endIndex - 6] ^= 0x80
        XCTAssertThrowsError(try crypto.open(corrupt, using: context, lastRX: counter - 1)) {
            XCTAssertEqual($0 as? CryptoError, .badMAC)
        }
    }

    func testMTUReassemblyAndCorruptEnvelope() throws {
        let context = CipherContext.preComm(name: Data("Fixture-E3".utf8))
        let frame = Frame(source: 0x21, destination: 0x3E, opcode: .preComm, index: 1, payload: Data(0..<50))
        let wire = try crypto.seal(codec.build(frame), using: context, counter: 0)
        for mtu in [1, 2, 3, 20, 63, Int.max] {
            var assembler = FrameAssembler()
            XCTAssertTrue(try assembler.append(Data([0x33, 0x5A, 0xA5, 0xFF, 0x5A])).isEmpty)
            let sliced = (Data([0x00]) + wire).dropFirst()
            let fragments = try codec.fragments(sliced, maxWriteBytes: mtu)
            XCTAssertTrue(fragments.allSatisfy { $0.count <= mtu })
            var result: [Data] = []
            for part in fragments.dropLast() { result += try assembler.append(part) }
            XCTAssertTrue(result.isEmpty)
            result += try assembler.append(XCTUnwrap(fragments.last) + wire)
            XCTAssertEqual(result, [wire, wire])
            XCTAssertEqual(try codec.parse(crypto.open(result[0], using: context, lastRX: 0).plain), frame)
        }
        var invalid = wire
        invalid[1] ^= 1
        XCTAssertThrowsError(try codec.validateWire(invalid)) { XCTAssertEqual($0 as? FrameError, .sync) }
        XCTAssertThrowsError(try codec.validateWire(wire.dropLast())) { XCTAssertEqual($0 as? FrameError, .length) }
        XCTAssertThrowsError(try codec.fragments(wire, maxWriteBytes: 0))
        invalid = wire
        invalid[invalid.endIndex - 4] ^= 1
        XCTAssertNoThrow(try codec.validateWire(invalid))
        XCTAssertThrowsError(try crypto.open(invalid, using: context, lastRX: 0)) {
            XCTAssertEqual($0 as? CryptoError, .badMAC)
        }
    }

    func testHandshakeManagerNormalReconnectAndMissingPairing() throws {
        let pairing = BLETestData.pairing
        var manager = HandshakeManager()
        for challenge in [Data(repeating: 1, count: 16), Data(repeating: 2, count: 16)] {
            let first = try manager.begin(pairing)
            XCTAssertEqual(first.opcode, .preComm)
            XCTAssertEqual(try manager.reserveTX(for: first), 0)
            let auth = try XCTUnwrap(manager.accept(BLETestData.preComm(challenge), counter: 0))
            XCTAssertEqual(auth.opcode, .auth)
            XCTAssertEqual(auth.payload, pairing.serial)
            XCTAssertEqual(try manager.reserveTX(for: auth), 2)
            XCTAssertNil(try manager.accept(BLETestData.reply(.auth, index: 1), counter: 7))
            XCTAssertEqual(manager.state, .ready)
            XCTAssertEqual(manager.lastRX, 7)
            XCTAssertThrowsError(try manager.commitReadRX(7))
            XCTAssertNoThrow(try manager.commitReadRX(8))
            let bypass = Frame(source: 0x3E, destination: 0x21, opcode: .setPwd,
                               index: 0, payload: Data(repeating: 5, count: 16))
            XCTAssertThrowsError(try manager.reserveTX(for: bypass))
            manager.reset()
            XCTAssertEqual(manager.lastRX, 0)
            XCTAssertEqual(manager.lastTX, 0)
        }
        _ = try manager.begin(pairing)
        XCTAssertThrowsError(try manager.accept(BLETestData.preComm(Data(repeating: 1, count: 16), index: 0), counter: 0)) {
            XCTAssertEqual($0 as? HandshakeError, .missingPairing)
        }
        XCTAssertEqual(manager.state, .failed)
    }

    func testHandshakeRejectsDuplicateAUTHReservationAndExhaustedRX() throws {
        var manager = HandshakeManager()
        let initial = try manager.begin(BLETestData.pairing)
        XCTAssertEqual(try manager.reserveTX(for: initial), 0)
        let auth = try XCTUnwrap(manager.accept(BLETestData.preComm(BLEAuditFixture.challenge), counter: 0))
        XCTAssertEqual(manager.state, .awaitingAuth)
        XCTAssertEqual(try manager.reserveTX(for: auth), 2)
        XCTAssertThrowsError(try manager.reserveTX(for: auth)) {
            XCTAssertEqual($0 as? HandshakeError, .invalidState)
        }
        XCTAssertEqual(manager.lastTX, 2)
        XCTAssertNil(try manager.accept(BLETestData.reply(.auth, index: 1), counter: .max))
        XCTAssertEqual(manager.lastRX, .max)
        let read = Frame(source: 0x3E, destination: 0x21, opcode: .read, index: 0x11, payload: Data([1]))
        XCTAssertThrowsError(try manager.reserveTX(for: read)) { XCTAssertEqual($0 as? CryptoError, .exhausted) }
        XCTAssertEqual(manager.lastTX, 2)
    }

    func testHandshakeDoesNotCommitRXForUnacceptedReplies() throws {
        try BLEAuditFixture.checkUnacceptedReplies()
    }

    @MainActor func testMotionDuringEventStreamAcquisitionAbortsRepairBeforeWrites() async throws {
        try await BLEAuditFixture.checkInterruptedRepair(streamEnds: false)
    }

    @MainActor func testStreamEndingDuringEventStreamAcquisitionAbortsRepairBeforeWrites() async throws {
        try await BLEAuditFixture.checkInterruptedRepair(streamEnds: true)
    }

    @MainActor func testRejectedPasswordWritePreservesCountersAndNonceDomain() async throws {
        try await BLEAuditFixture.checkRejectedPasswordWrite()
    }

    @MainActor func testDisconnectedSnapshotDoesNotReportMotionFromStaleSpeed() {
        var snapshot = ParkedSnapshot()
        snapshot.telemetry.speedMPH = .stale(12, lastMeasured: Date(timeIntervalSince1970: 0))
        XCTAssertEqual(snapshot.telemetry.speedMPH.value, 12)
        XCTAssertFalse(snapshot.moving)
        snapshot.telemetry.speedMPH = .measured(12, at: Date(timeIntervalSince1970: 0))
        XCTAssertFalse(snapshot.moving)
        snapshot.connected = true
        XCTAssertTrue(snapshot.moving)
    }

    private func hex(_ value: String) throws -> Data {
        let bytes = Array(value.utf8)
        guard bytes.count.isMultiple(of: 2),
              bytes.allSatisfy({ (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0) }) else {
            throw CryptoError.invalidSize
        }
        return try Data(stride(from: 0, to: bytes.count, by: 2).map {
            try XCTUnwrap(UInt8(String(decoding: bytes[$0..<($0 + 2)], as: UTF8.self), radix: 16))
        })
    }

    private struct HardwareVectors: Decodable {
        let schemaVersion: Int?
        let status: String
        let frameGeneration: String?
        let vectors: [Row]

        struct Row: Decodable {
            let board, register: UInt8
            let txCounter, rxCounter: UInt16
            let challengeHex, txNonceHex, rxNonceHex: String
            let plaintextTxHex, decryptedRxHex, encryptedTxHex, encryptedRxHex: String
            let txMacHex, rxMacHex: String
        }
    }
}

enum BLETestData {
    static let pairing = Pairing(name: Data("Fixture-E3".utf8), serial: Data("0123456789ABCD".utf8),
                                 password: Data(0x10..<0x20))

    static func preComm(_ challenge: Data, index: UInt8 = 1) -> Frame {
        reply(.preComm, index: index, payload: challenge + pairing.serial)
    }

    static func reply(_ opcode: Opcode, index: UInt8, payload: Data = Data()) -> Frame {
        Frame(source: 0x21, destination: 0x3E, opcode: opcode, index: index, payload: payload)
    }
}
