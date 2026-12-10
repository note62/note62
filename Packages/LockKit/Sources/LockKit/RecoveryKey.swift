import Foundation

#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif

/// Recovery key: 256 bits of entropy written as 24 BIP-39 English words (23 words of data plus the 24th word carrying
/// the last 3 bits of entropy and the 8-bit checksum, i.e. the first byte of SHA-256 of the entropy).
///
/// The recovery key is a second, independent wrapping key for the vault private key. It has full entropy, so it needs no
/// slow KDF (HKDF-SHA256 is enough). Print it or store it offline; it is never written to the vault.
public struct RecoveryKey: Sendable, Equatable {
    /// The 32 bytes of entropy.
    public let entropy: Data

    public init(entropy: Data) throws {
        guard entropy.count == 32 else { throw LockError.invalidRecoveryKey(.wrongEntropyLength(entropy.count)) }
        self.entropy = entropy
    }

    /// Generates a fresh recovery key.
    public static func generate(random: any LockRandom = SystemLockRandom()) throws -> RecoveryKey {
        try RecoveryKey(entropy: LockBytes.randomData(random, 32))
    }

    /// The 24 words.
    public var words: [String] {
        let checksum = Array(SHA256.hash(data: entropy))[0]
        var bits = [UInt8](entropy) + [checksum]
        defer { LockBytes.wipe(&bits) }
        return (0..<24).map { index in
            var value = 0
            for bit in 0..<11 {
                let position = index * 11 + bit
                value = (value << 1) | Int((bits[position / 8] >> UInt8(7 - position % 8)) & 1)
            }
            return BIP39WordList.words[value]
        }
    }

    /// Words joined by single spaces.
    public var phrase: String { words.joined(separator: " ") }

    /// Parses a phrase (any case, any whitespace between words). Validates word count, words and checksum.
    public init(phrase: String) throws {
        try self.init(words: phrase.split(whereSeparator: { $0.isWhitespace }).map { String($0) })
    }

    public init(words: [String]) throws {
        guard words.count == 24 else { throw LockError.invalidRecoveryKey(.wrongWordCount(words.count)) }
        var bits = [UInt8](repeating: 0, count: 33)
        defer { LockBytes.wipe(&bits) }
        for (index, word) in words.enumerated() {
            guard let value = RecoveryKey.index[word.lowercased()] else {
                throw LockError.invalidRecoveryKey(.unknownWord(position: index + 1))
            }
            for bit in 0..<11 where (value >> (10 - bit)) & 1 == 1 {
                let position = index * 11 + bit
                bits[position / 8] |= UInt8(1 << (7 - position % 8))
            }
        }
        let entropy = Data(bits[0..<32])
        let expected = Array(SHA256.hash(data: entropy))[0]
        guard LockBytes.constantTimeEquals([bits[32]], [expected]) else {
            throw LockError.invalidRecoveryKey(.badChecksum)
        }
        self.entropy = entropy
    }

    private static let index: [String: Int] = {
        var result: [String: Int] = [:]
        for (position, word) in BIP39WordList.words.enumerated() { result[word] = position }
        return result
    }()
}
