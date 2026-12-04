import Foundation
import CommonCrypto
import CryptoKit

enum Encryption2Error: LocalizedError {
    case invalidFrame
    case notInitialized
    case sessionMissing
    case counterOutOfRange
    case frameTooShort
    case lengthMismatch(String, Int)
    case aesFailure(Int32)

    var errorDescription: String? {
        switch self {
        case .invalidFrame: return "Invalid Ninebot plain frame"
        case .notInitialized: return "Encryption2 is not initialized"
        case .sessionMissing: return "Encryption2 session has not been established"
        case .counterOutOfRange: return "Encryption2 counter out of range"
        case .frameTooShort: return "Encryption2 frame is too short"
        case .lengthMismatch(let label, let length):
            return "\(label) must be \(length) bytes"
        case .aesFailure(let status):
            return "AES-ECB failed with status \(status)"
        }
    }
}

struct DecryptedFrame {
    let counter: Int
    let valid: Bool
    let plain: Data
}

/// Port of NinebotEncryption2.java — AES-128-ECB block cipher plus SHA-1 key derivation.
final class NinebotEncryption2 {
    static let apkConstant = Data([
        0x97, 0xCF, 0xB8, 0x02, 0x84, 0x41, 0x43, 0xDE,
        0x56, 0x00, 0x2B, 0x3B, 0x34, 0x78, 0x0A, 0x5D,
    ])

    private let first16: Data
    private let fallbackPassword: Data
    private let initialMask: Data?
    private var sessionKey: Data?
    private var authParameter: Data?
    private let lock = NSRecursiveLock()

    init(bluetoothName: String) {
        let ascii = NinebotEncryption2.asciiBytes(bluetoothName)
        var head = Data(count: 16)
        let headCount = min(16, ascii.count)
        if headCount > 0 {
            head.replaceSubrange(0..<headCount, with: ascii.prefix(headCount))
        }
        first16 = head
        fallbackPassword = ascii.count > 16 ? Data(ascii.suffix(16)) : head
        let digest = NinebotEncryption2.sha1(head + NinebotEncryption2.apkConstant)
        initialMask = try? NinebotEncryption2.aesBlock(
            key: NinebotEncryption2.keyFromDigest(digest),
            block: NinebotEncryption2.apkConstant
        )
    }

    func establish(password16: Data, auth16: Data) throws {
        lock.lock()
        defer { lock.unlock() }
        guard password16.count == 16 else {
            throw Encryption2Error.lengthMismatch("password", 16)
        }
        guard auth16.count == 16 else {
            throw Encryption2Error.lengthMismatch("auth", 16)
        }
        sessionKey = NinebotEncryption2.keyFromDigest(NinebotEncryption2.sha1(password16 + auth16))
        authParameter = auth16
    }

    func establishPairing(auth16: Data) throws {
        try establish(password16: fallbackPassword, auth16: auth16)
    }

    func encryptInitial(plainFrame: Data) throws -> Data {
        lock.lock()
        defer { lock.unlock() }
        try NinebotEncryption2.requireFrame(plainFrame)
        guard let mask = initialMask else { throw Encryption2Error.notInitialized }

        var body = Data(count: plainFrame.count - 3)
        var sum = 0
        for index in 3..<plainFrame.count {
            let value = Int(plainFrame[index])
            body[index - 3] = plainFrame[index] ^ mask[(index - 3) & 15]
            sum = (sum + value) & 0xFFFF
        }
        let complemented = (~sum) & 0xFFFF
        var output = Data(plainFrame.prefix(3))
        output.append(body)
        output.append(contentsOf: [
            0, 0,
            UInt8(complemented & 0xFF),
            UInt8((complemented >> 8) & 0xFF),
            0, 0,
        ])
        return output
    }

    func decryptInitial(_ encryptedFrame: Data) throws -> Data {
        lock.lock()
        defer { lock.unlock() }
        guard encryptedFrame.count >= 9 else { throw Encryption2Error.frameTooShort }
        guard let mask = initialMask else { throw Encryption2Error.notInitialized }
        var plain = Data(encryptedFrame.prefix(encryptedFrame.count - 6))
        for index in 3..<plain.count {
            plain[index] ^= mask[(index - 3) & 15]
        }
        return plain
    }

    func encryptFrame(counter: Int, plainFrame: Data) throws -> Data {
        lock.lock()
        defer { lock.unlock() }
        try requireSessionLocked()
        try NinebotEncryption2.requireFrame(plainFrame)
        guard counter >= 1, counter <= 0xFFFF else { throw Encryption2Error.counterOutOfRange }

        let body = try counterXorLocked(counter: counter, body: Data(plainFrame[3...]))
        let tag = try macLocked(counter: counter, plainFrame: plainFrame)
        var output = Data(plainFrame.prefix(3))
        output.append(body)
        output.append(tag)
        output.append(contentsOf: [UInt8((counter >> 8) & 0xFF), UInt8(counter & 0xFF)])
        return output
    }

    func decryptFrame(_ encryptedFrame: Data) throws -> DecryptedFrame {
        lock.lock()
        defer { lock.unlock() }
        try requireSessionLocked()
        guard encryptedFrame.count >= 9 else { throw Encryption2Error.frameTooShort }

        let length = encryptedFrame.count
        let counter = (Int(encryptedFrame[length - 2]) << 8) | Int(encryptedFrame[length - 1])
        let body = try counterXorLocked(counter: counter, body: Data(encryptedFrame[3..<(length - 6)]))
        var plain = Data(encryptedFrame.prefix(3))
        plain.append(body)
        let expected = try macLocked(counter: counter, plainFrame: plain)
        var valid = true
        for index in 0..<4 where expected[index] != encryptedFrame[length - 6 + index] {
            valid = false
        }
        return DecryptedFrame(counter: counter, valid: valid, plain: plain)
    }

    // MARK: - Internals (caller holds the lock)

    private func counterXorLocked(counter: Int, body: Data) throws -> Data {
        let nonce = makeNonce(counter: counter)
        guard let key = sessionKey else { throw Encryption2Error.sessionMissing }
        var result = Data(count: body.count)
        var blockIndex = 1
        var offset = 0
        while offset < body.count {
            var block = Data(count: 16)
            block[0] = 1
            block.replaceSubrange(1..<14, with: nonce)
            block[15] = UInt8(blockIndex & 0xFF)
            let mask = try NinebotEncryption2.aesBlock(key: key, block: block)
            let count = min(16, body.count - offset)
            for index in 0..<count {
                result[offset + index] = body[offset + index] ^ mask[index]
            }
            offset += 16
            blockIndex += 1
        }
        return result
    }

    private func macLocked(counter: Int, plainFrame: Data) throws -> Data {
        let nonce = makeNonce(counter: counter)
        guard let key = sessionKey else { throw Encryption2Error.sessionMissing }

        var block = Data(count: 16)
        block[0] = 0x59
        block.replaceSubrange(1..<14, with: nonce)
        block[15] = UInt8((plainFrame.count - 3) & 0xFF)
        var state = try NinebotEncryption2.aesBlock(key: key, block: block)

        let header = NinebotEncryption2.paddedBlock(plainFrame.prefix(3))
        state = try NinebotEncryption2.aesBlock(key: key, block: NinebotEncryption2.xor(state, header))

        var offset = 3
        while offset < plainFrame.count {
            let length = min(16, plainFrame.count - offset)
            var bodyBlock = Data(count: 16)
            bodyBlock.replaceSubrange(0..<length, with: plainFrame[offset..<(offset + length)])
            state = try NinebotEncryption2.aesBlock(key: key, block: NinebotEncryption2.xor(state, bodyBlock))
            offset += 16
        }

        block[0] = 1
        block[15] = 0
        let mask = try NinebotEncryption2.aesBlock(key: key, block: block)
        var tag = Data(count: 4)
        for index in 0..<4 {
            tag[index] = state[index] ^ mask[index]
        }
        return tag
    }

    private func makeNonce(counter: Int) -> Data {
        var nonce = Data(count: 13)
        nonce[2] = UInt8((counter >> 8) & 0xFF)
        nonce[3] = UInt8(counter & 0xFF)
        if let auth = authParameter, auth.count >= 8 {
            nonce.replaceSubrange(4..<12, with: auth.prefix(8))
        }
        return nonce
    }

    private func requireSessionLocked() throws {
        if sessionKey == nil || authParameter == nil { throw Encryption2Error.sessionMissing }
    }

    // MARK: - Static helpers

    private static func asciiBytes(_ value: String) -> Data {
        var output = Data()
        for unit in value.utf16 {
            output.append(unit <= 0x7F ? UInt8(unit & 0xFF) : UInt8(ascii: "?"))
        }
        return output
    }

    private static func requireFrame(_ frame: Data) throws {
        guard frame.count >= 3, frame[0] == 0x5A, frame[1] == 0xA5 else {
            throw Encryption2Error.invalidFrame
        }
    }

    private static func keyFromDigest(_ digest: Data) -> Data {
        Data(digest.prefix(16))
    }

    static func sha1(_ data: Data) -> Data {
        Data(Insecure.SHA1.hash(data: data))
    }

    static func md5(_ data: Data) -> Data {
        Data(Insecure.MD5.hash(data: data))
    }

    static func aesBlock(key: Data, block: Data) throws -> Data {
        var output = Data(count: kCCBlockSizeAES128)
        let outputCount = output.count
        let status = output.withUnsafeMutableBytes { outputBytes -> CCCryptorStatus in
            guard let outputBase = outputBytes.bindMemory(to: UInt8.self).baseAddress else {
                return CCCryptorStatus(kCCMemoryFailure)
            }
            return key.withUnsafeBytes { keyBytes -> CCCryptorStatus in
                guard let keyBase = keyBytes.bindMemory(to: UInt8.self).baseAddress else {
                    return CCCryptorStatus(kCCMemoryFailure)
                }
                return block.withUnsafeBytes { blockBytes -> CCCryptorStatus in
                    guard let blockBase = blockBytes.bindMemory(to: UInt8.self).baseAddress else {
                        return CCCryptorStatus(kCCMemoryFailure)
                    }
                    return CCCrypt(
                        CCOperation(kCCEncrypt),
                        CCAlgorithm(kCCAlgorithmAES),
                        CCOptions(kCCOptionECBMode),
                        keyBase, key.count,
                        nil,
                        blockBase, block.count,
                        outputBase, outputCount,
                        nil
                    )
                }
            }
        }
        guard status == CCCryptorStatus(kCCSuccess) else {
            throw Encryption2Error.aesFailure(Int32(status))
        }
        return output
    }

    private static func paddedBlock(_ source: Data) -> Data {
        var result = Data(count: 16)
        let count = min(source.count, 16)
        if count > 0 {
            result.replaceSubrange(0..<count, with: source.prefix(count))
        }
        return result
    }

    private static func xor(_ left: Data, _ right: Data) -> Data {
        precondition(left.count == right.count, "XOR inputs must have the same length")
        var result = Data(count: left.count)
        for index in 0..<result.count {
            result[index] = left[index] ^ right[index]
        }
        return result
    }

    static func randomBytes(_ length: Int) -> Data {
        var output = Data(count: length)
        let status = output.withUnsafeMutableBytes { bytes -> Int32 in
            guard let base = bytes.bindMemory(to: UInt8.self).baseAddress else { return -1 }
            return SecRandomCopyBytes(kSecRandomDefault, length, base)
        }
        if status != errSecSuccess {
            for index in 0..<length {
                output[index] = UInt8.random(in: 0...255)
            }
        }
        return output
    }
}
