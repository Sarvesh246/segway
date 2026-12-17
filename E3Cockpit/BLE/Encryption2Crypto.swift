import CommonCrypto
import Foundation

enum CryptoError: Error, Sendable, Equatable {
    case invalidSize
    case commonCrypto(Int32)
    case invalidOutput
    case badMAC
    case replay
    case exhausted
    case wrongMode
}

enum CipherContext: Sendable, Equatable {
    case preComm(name: Data)
    case sn(key: Data, challenge: Data)
}

struct Opened: Sendable, Equatable {
    let plain: Data
    let counter: UInt16
}

protocol Encryption2Crypto: Sendable {
    func encryptBlock(_ block: Data, key: Data) throws -> Data
    func deriveKey(_ first: Data, _ second: Data) throws -> Data
    func nonce(counter: UInt16, challenge: Data) throws -> Data
    func ctr(_ body: Data, key: Data, nonce: Data) throws -> Data
    func mac(header: Data, body: Data, key: Data, nonce: Data) throws -> Data
    func seal(_ plain: Data, using context: CipherContext, counter: UInt16) throws -> Data
    func open(_ wire: Data, using context: CipherContext, lastRX: UInt16) throws -> Opened
}

struct DefaultEncryption2Crypto: Encryption2Crypto, Sendable {
    static let gen2F = Data([
        0x97, 0xCF, 0xB8, 0x02, 0x84, 0x41, 0x43, 0xDE,
        0x56, 0x00, 0x2B, 0x3B, 0x34, 0x78, 0x0A, 0x5D
    ])

    func encryptBlock(_ block: Data, key: Data) throws -> Data {
        guard block.count == kCCBlockSizeAES128, key.count == kCCKeySizeAES128 else {
            throw CryptoError.invalidSize
        }
        var output = Data(count: kCCBlockSizeAES128)
        var moved = 0
        let status = output.withUnsafeMutableBytes { outBuf in
            block.withUnsafeBytes { inBuf in
                key.withUnsafeBytes { keyBuf in
                    CCCrypt(
                        CCOperation(kCCEncrypt), CCAlgorithm(kCCAlgorithmAES128),
                        CCOptions(kCCOptionECBMode), keyBuf.baseAddress, kCCKeySizeAES128,
                        nil, inBuf.baseAddress, kCCBlockSizeAES128,
                        outBuf.baseAddress, kCCBlockSizeAES128, &moved
                    )
                }
            }
        }
        guard status == CCCryptorStatus(kCCSuccess) else { throw CryptoError.commonCrypto(Int32(status)) }
        guard moved == kCCBlockSizeAES128 else { throw CryptoError.invalidOutput }
        return output
    }

    func deriveKey(_ first: Data, _ second: Data) throws -> Data {
        var input = Data(capacity: 32)
        input.append(rightZeroPad16(Data(first.prefix(16))))
        input.append(rightZeroPad16(Data(second.prefix(16))))
        var digest = [UInt8](repeating: 0, count: Int(CC_SHA1_DIGEST_LENGTH))
        input.withUnsafeBytes { _ = CC_SHA1($0.baseAddress, CC_LONG(input.count), &digest) }
        return Data(digest.prefix(16))
    }

    func nonce(counter: UInt16, challenge: Data) throws -> Data {
        guard challenge.count == 16 else { throw CryptoError.invalidSize }
        return Data([0x00, 0x00, UInt8(counter >> 8), UInt8(counter & 0xFF)]) + challenge.prefix(8) + Data([0x00])
    }

    func ctr(_ body: Data, key: Data, nonce: Data) throws -> Data {
        guard key.count == 16, nonce.count == 13 else { throw CryptoError.invalidSize }
        guard !body.isEmpty else { return Data() }
        var out = Data(capacity: body.count)
        var offset = body.startIndex
        var blockIndex: UInt8 = 1
        while offset < body.endIndex {
            let stream = try encryptBlock(Data([0x01]) + nonce + Data([0x00, blockIndex]), key: key)
            let end = min(offset + 16, body.endIndex)
            for (i, byte) in body[offset..<end].enumerated() { out.append(byte ^ stream[i]) }
            offset = end
            if offset < body.endIndex {
                guard blockIndex < UInt8.max else { throw CryptoError.invalidSize }
                blockIndex += 1
            }
        }
        return out
    }

    func mac(header: Data, body: Data, key: Data, nonce: Data) throws -> Data {
        guard key.count == 16, nonce.count == 13, header.count == 3, body.count <= 255 else {
            throw CryptoError.invalidSize
        }
        let b0 = Data([0x59]) + nonce + Data([0x00, UInt8(body.count)])
        var x = try encryptBlock(b0, key: key)
        x = try encryptBlock(xor(x, rightZeroPad16(header)), key: key)
        var offset = body.startIndex
        while offset < body.endIndex {
            let end = min(offset + 16, body.endIndex)
            x = try encryptBlock(xor(x, rightZeroPad16(Data(body[offset..<end]))), key: key)
            offset = end
        }
        return Data(x.prefix(4))
    }

    func seal(_ plain: Data, using context: CipherContext, counter: UInt16) throws -> Data {
        let (_, header, body) = try splitEnvelope(plain, extraBytes: 7)
        switch context {
        case .preComm(let name):
            guard !name.isEmpty else { throw CryptoError.invalidSize }
            guard counter == 0 else { throw CryptoError.wrongMode }
            let pad = try encryptBlock(Self.gen2F, key: try deriveKey(name, Self.gen2F))
            let csum = legacyChecksum(body)
            let tail = Data([0x00, 0x00, UInt8(csum & 0xFF), UInt8(csum >> 8), 0x00, 0x00])
            return header + xorRepeating(body, pad: pad) + tail
        case .sn(let key, let challenge):
            guard key.count == 16, challenge.count == 16 else { throw CryptoError.invalidSize }
            guard counter > 0 else { throw CryptoError.wrongMode }
            let n = try nonce(counter: counter, challenge: challenge)
            let encBody = try ctr(body, key: key, nonce: n)
            let tag = try authTag(header: header, body: body, key: key, nonce: n)
            return header + encBody + tag + Data([UInt8(counter >> 8), UInt8(counter & 0xFF)])
        }
    }

    func open(_ wire: Data, using context: CipherContext, lastRX: UInt16) throws -> Opened {
        let (payloadLen, header, rest) = try splitEnvelope(wire, extraBytes: 13)
        let encBody = Data(rest.prefix(4 + payloadLen))
        let tail = Data(rest.suffix(6))
        let counter = (UInt16(tail[tail.startIndex + 4]) << 8) | UInt16(tail[tail.startIndex + 5])

        switch context {
        case .preComm(let name):
            guard !name.isEmpty else { throw CryptoError.invalidSize }
            guard counter == 0 else { throw CryptoError.wrongMode }
            guard tail[tail.startIndex] == 0x00, tail[tail.startIndex + 1] == 0x00 else { throw CryptoError.badMAC }
            let pad = try encryptBlock(Self.gen2F, key: try deriveKey(name, Self.gen2F))
            let plainBody = xorRepeating(encBody, pad: pad)
            let actual = UInt16(tail[tail.startIndex + 2]) | (UInt16(tail[tail.startIndex + 3]) << 8)
            guard actual == legacyChecksum(plainBody) else { throw CryptoError.badMAC }
            return Opened(plain: header + plainBody, counter: 0)
        case .sn(let key, let challenge):
            guard key.count == 16, challenge.count == 16 else { throw CryptoError.invalidSize }
            guard counter > 0 else { throw CryptoError.wrongMode }
            guard counter > lastRX else { throw CryptoError.replay }
            let n = try nonce(counter: counter, challenge: challenge)
            let plainBody = try ctr(encBody, key: key, nonce: n)
            let expectedTag = try authTag(header: header, body: plainBody, key: key, nonce: n)
            guard constantTimeEquals(expectedTag, Data(tail.prefix(4))) else { throw CryptoError.badMAC }
            return Opened(plain: header + plainBody, counter: counter)
        }
    }

    private func splitEnvelope(_ data: Data, extraBytes: Int) throws -> (Int, Data, Data) {
        guard data.count >= extraBytes,
              data[data.startIndex] == ScooterBLEConstants.sync0,
              data[data.startIndex + 1] == ScooterBLEConstants.sync1 else {
            throw CryptoError.invalidSize
        }
        let payloadLen = Int(data[data.startIndex + 2])
        guard payloadLen <= ScooterBLEConstants.maxPayloadLength,
              data.count == payloadLen + extraBytes else {
            throw CryptoError.invalidSize
        }
        return (
            payloadLen,
            Data(data[data.startIndex..<(data.startIndex + 3)]),
            Data(data[(data.startIndex + 3)..<data.endIndex])
        )
    }

    private func authTag(header: Data, body: Data, key: Data, nonce: Data) throws -> Data {
        let m = try mac(header: header, body: body, key: key, nonce: nonce)
        let s0 = try encryptBlock(Data([0x01]) + nonce + Data([0x00, 0x00]), key: key)
        return xor(m, Data(s0.prefix(4)))
    }

    func nonceDomain(_ context: CipherContext) -> Data? {
        guard case .sn(let key, let challenge) = context else { return nil }
        let input = key + challenge.prefix(8)
        var digest = [UInt8](repeating: 0, count: Int(CC_SHA256_DIGEST_LENGTH))
        input.withUnsafeBytes { _ = CC_SHA256($0.baseAddress, CC_LONG(input.count), &digest) }
        return Data(digest)
    }

    private func rightZeroPad16(_ data: Data) -> Data {
        if data.count >= 16 { return Data(data.prefix(16)) }
        return data + Data(repeating: 0, count: 16 - data.count)
    }

    private func xor(_ lhs: Data, _ rhs: Data) -> Data {
        Data(zip(lhs, rhs).map(^))
    }

    private func xorRepeating(_ data: Data, pad: Data) -> Data {
        Data(data.enumerated().map { index, byte in byte ^ pad[index % pad.count] })
    }

    private func legacyChecksum(_ body: Data) -> UInt16 {
        let sum = body.reduce(0) { $0 + Int($1) }
        return UInt16((~sum) & 0xFFFF)
    }

    private func constantTimeEquals(_ lhs: Data, _ rhs: Data) -> Bool {
        guard lhs.count == rhs.count else { return false }
        var diff: UInt8 = 0
        for (a, b) in zip(lhs, rhs) { diff |= a ^ b }
        return diff == 0
    }
}
