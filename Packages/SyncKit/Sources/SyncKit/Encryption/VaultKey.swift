import Foundation
import LockKit

#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif

/// The 256-bit key of an encrypted vault, in memory. Everything else (content keys, name keys, the key check) is
/// derived from it with HKDF, so a password change only wraps this key again and never touches the data.
///
/// `@unchecked Sendable`: every stored key is an immutable value; swift-crypto on Linux does not declare
/// `SymmetricKey` `Sendable`. Never printed: the description is fixed.
public final class VaultKey: @unchecked Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    static let length = 32

    let rootKey: SymmetricKey
    /// The key of the names as bytes, held once (the AES-GCM-SIV code takes bytes, see ``NameSIV``).
    let nameKeyBytes: Data
    let checkKey: SymmetricKey

    /// A key from its 32 bytes (a key store gives them back).
    public init(rawBytes: Data) throws {
        guard rawBytes.count == Self.length else { throw VaultEncryptionError.invalidKey }
        let rootKey = SymmetricKey(data: rawBytes)
        self.rootKey = rootKey
        nameKeyBytes = Self.derive(rootKey, "N62 name encryption key v1").withUnsafeBytes { Data($0) }
        checkKey = Self.derive(rootKey, "N62 key check v1")
    }

    /// A fresh random key.
    public static func generate(random: any LockRandom = SystemLockRandom()) throws -> VaultKey {
        let bytes = random.bytes(length)
        guard bytes.count == length else { throw VaultEncryptionError.randomSourceFailure }
        return try VaultKey(rawBytes: Data(bytes))
    }

    /// The 32 bytes, for a ``VaultKeyStore`` (Keychain) only.
    public func exportedBytes() -> Data { rootKey.withUnsafeBytes { Data($0) } }

    public var description: String { "VaultKey(redacted)" }
    public var debugDescription: String { description }

    /// Key of one file: HKDF over the vault key with the random salt stored in the file, so no key is ever used
    /// for two files.
    func contentKey(salt: Data) -> SymmetricKey {
        HKDF<SHA256>.deriveKey(
            inputKeyMaterial: rootKey, salt: salt, info: Data("N62 file key v1".utf8), outputByteCount: Self.length)
    }

    /// Public proof that a key belongs to a header: HMAC of the vault ID under a derived key. It lets a key from the
    /// Keychain be checked against the header without the password and tells nothing about the key.
    func check(vaultID: String) -> Data {
        Data(HMAC<SHA256>.authenticationCode(for: Data(vaultID.utf8), using: checkKey))
    }

    private static func derive(_ key: SymmetricKey, _ label: String) -> SymmetricKey {
        HKDF<SHA256>.deriveKey(
            inputKeyMaterial: key, salt: Data(), info: Data(label.utf8), outputByteCount: length)
    }
}

/// Where a device keeps the vault key between sessions (the Keychain in the app, memory in tests). `account`
/// identifies the vault on this device; the key is never written anywhere else and never logged.
public protocol VaultKeyStore: Sendable {
    func loadKey(account: String) async throws -> VaultKey?
    func saveKey(_ key: VaultKey, account: String) async throws
    func removeKey(account: String) async throws
}

/// ``VaultKeyStore`` in memory, for tests and previews.
public actor InMemoryVaultKeyStore: VaultKeyStore {
    private var keys: [String: Data] = [:]

    public init() {}

    public func loadKey(account: String) throws -> VaultKey? {
        try keys[account].map { try VaultKey(rawBytes: $0) }
    }

    public func saveKey(_ key: VaultKey, account: String) {
        keys[account] = key.exportedBytes()
    }

    public func removeKey(account: String) {
        keys[account] = nil
    }
}

/// Small helpers for secret bytes (best effort: Swift gives no hard guarantee about copies).
enum VaultBytes {
    static func wipe(_ data: inout Data) {
        guard !data.isEmpty else { return }
        data.resetBytes(in: 0..<data.count)
    }

    /// Equality that does not stop at the first different byte.
    static func constantTimeEquals(_ lhs: Data, _ rhs: Data) -> Bool {
        guard lhs.count == rhs.count else { return false }
        var difference: UInt8 = 0
        for (left, right) in zip(lhs, rhs) { difference |= left ^ right }
        return difference == 0
    }
}
