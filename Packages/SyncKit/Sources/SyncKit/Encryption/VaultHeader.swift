import Foundation
import LockKit

#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif

/// The header of an encrypted vault, stored in the clear on the server as `n62-vault.json` at the root. It carries
/// what a new device needs to open the vault with the password (KDF parameters, the vault key wrapped by the
/// password) and, if set up, the vault key wrapped by the recovery key. Nothing in it is secret on its own.
public struct VaultHeader: Codable, Equatable, Sendable {
    public static let formatName = "note62-vault"
    public static let currentVersion = 1
    public static let cipherName = "AES-256-GCM"
    /// The name on the server. A real file name is always an encrypted token (Base64URL, no dot), so it cannot
    /// collide with one.
    public static let fileName = "n62-vault.json"

    /// The password KDF: Argon2id (RFC 9106, version 1.3), the only one. `iterations` is the number of passes `t`;
    /// `memoryKiB` (`m`) and `parallelism` (`p`) are required for Argon2id. The header of an older version (PBKDF2) is
    /// refused with ``VaultEncryptionError/unsupportedKDF(_:)``.
    public struct PasswordKDF: Codable, Equatable, Sendable {
        public static let argon2id = "Argon2id"
        public var alg: String
        public var iterations: Int
        public var salt: Data
        public var memoryKiB: Int?
        public var parallelism: Int?

        public init(alg: String, iterations: Int, salt: Data, memoryKiB: Int? = nil, parallelism: Int? = nil) {
            self.alg = alg
            self.iterations = iterations
            self.salt = salt
            self.memoryKiB = memoryKiB
            self.parallelism = parallelism
        }
    }

    /// The vault key sealed with AES-256-GCM (`sealed` = ciphertext + tag, 48 bytes).
    public struct Wrap: Codable, Equatable, Sendable {
        public var nonce: Data
        public var sealed: Data
    }

    public var format: String
    public var version: Int
    /// Identifies the vault (random, Base64URL); part of the identifier of the remote store.
    public var vaultID: String
    public var cipher: String
    /// HMAC of the vault ID under a key derived from the vault key (``VaultKey/check(vaultID:)``).
    public var keyCheck: Data
    public var kdf: PasswordKDF
    public var passwordWrap: Wrap
    public var recoveryWrap: Wrap?

    // MARK: Parsing

    public static func parse(_ data: Data) throws -> VaultHeader {
        let header: VaultHeader
        do {
            header = try JSONDecoder().decode(VaultHeader.self, from: data)
        } catch {
            throw VaultEncryptionError.invalidHeader("not a readable header")
        }
        guard header.format == formatName else { throw VaultEncryptionError.invalidHeader("unknown format") }
        guard header.version == currentVersion else {
            throw header.version > currentVersion
                ? VaultEncryptionError.unsupportedVersion(header.version)
                : VaultEncryptionError.invalidHeader("unknown version")
        }
        guard header.cipher == cipherName else { throw VaultEncryptionError.invalidHeader("unknown cipher") }
        guard let id = Base64URL.decode(header.vaultID), id.count == 16, header.keyCheck.count == 32,
            header.passwordWrap.isWellFormed, header.recoveryWrap?.isWellFormed ?? true
        else { throw VaultEncryptionError.invalidHeader("inconsistent sizes") }
        return header
    }

    public func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(self)
    }

    // MARK: Creating and opening

    /// A new header around `key`. Passing the pieces of randomness makes the result reproducible for the format
    /// test vectors; the callers draw them from the configured random source.
    static func make(  // swiftlint:disable:this function_parameter_count
        key: VaultKey, vaultID: String, password: String, kdf: PasswordKDF, passwordNonce: Data,
        recovery: (key: RecoveryKey, nonce: Data)?, policy: VaultEncryptionPolicy
    ) throws -> VaultHeader {
        var header = VaultHeader(
            format: formatName, version: currentVersion, vaultID: vaultID, cipher: cipherName,
            keyCheck: key.check(vaultID: vaultID), kdf: kdf,
            passwordWrap: Wrap(nonce: Data(), sealed: Data()), recoveryWrap: nil)
        try header.setPassword(password, for: key, nonce: passwordNonce, kdf: kdf, policy: policy)
        if let recovery { try header.setRecovery(recovery.key, for: key, nonce: recovery.nonce) }
        return header
    }

    mutating func setPassword(
        _ password: String, for key: VaultKey, nonce: Data, kdf: PasswordKDF, policy: VaultEncryptionPolicy
    ) throws {
        let kek = try VaultHeader.deriveKey(password: password, kdf: kdf, policy: policy)
        self.kdf = kdf
        passwordWrap = try VaultHeader.seal(key, with: kek, nonce: nonce, aad: passwordAAD)
    }

    mutating func setRecovery(_ recovery: RecoveryKey, for key: VaultKey, nonce: Data) throws {
        recoveryWrap = try VaultHeader.seal(
            key, with: recoveryWrappingKey(recovery), nonce: nonce, aad: recoveryAAD)
    }

    /// Removes the wrap of the recovery key: nothing opens the vault with a recovery key any more.
    mutating func removeRecovery() { recoveryWrap = nil }

    func unlock(password: String, policy: VaultEncryptionPolicy) throws -> VaultKey {
        let kek = try VaultHeader.deriveKey(password: password, kdf: kdf, policy: policy)
        return try open(passwordWrap, kek, aad: passwordAAD, failure: .wrongPassword)
    }

    func unlock(recoveryKey: RecoveryKey) throws -> VaultKey {
        guard let wrap = recoveryWrap else { throw VaultEncryptionError.noRecoveryKey }
        return try open(wrap, recoveryWrappingKey(recoveryKey), aad: recoveryAAD, failure: .wrongRecoveryKey)
    }

    /// True when `key` is the key this header belongs to (no password needed).
    public func matches(_ key: VaultKey) -> Bool {
        VaultBytes.constantTimeEquals(key.check(vaultID: vaultID), keyCheck)
    }

    private func open(_ wrap: Wrap, _ kek: SymmetricKey, aad: Data, failure: VaultEncryptionError) throws -> VaultKey {
        do {
            let box = try AES.GCM.SealedBox(
                nonce: AES.GCM.Nonce(data: wrap.nonce), ciphertext: wrap.sealed.dropLast(VaultCrypto.tagLength),
                tag: wrap.sealed.suffix(VaultCrypto.tagLength))
            var opened = try AES.GCM.open(box, using: kek, authenticating: aad)
            defer { VaultBytes.wipe(&opened) }
            let key = try VaultKey(rawBytes: opened)
            // A server cannot make a wrong key pass by editing the check: it must open under the right key too.
            guard matches(key) else { throw failure }
            return key
        } catch {
            throw failure
        }
    }

    private static func seal(_ key: VaultKey, with kek: SymmetricKey, nonce: Data, aad: Data) throws -> Wrap {
        var bytes = key.exportedBytes()
        defer { VaultBytes.wipe(&bytes) }
        let sealed = try AES.GCM.seal(
            bytes, using: kek, nonce: AES.GCM.Nonce(data: nonce), authenticating: aad)
        return Wrap(nonce: nonce, sealed: sealed.ciphertext + sealed.tag)
    }

    // MARK: Keys and associated data

    /// Argon2id of the password (NFC, like the locked notes), after the parameters passed the policy. The one
    /// implementation is that of the locked notes (`LockKit.Argon2id`).
    static func deriveKey(password: String, kdf: PasswordKDF, policy: VaultEncryptionPolicy) throws -> SymmetricKey {
        guard !password.isEmpty else { throw VaultEncryptionError.emptyPassword }
        try policy.validate(kdf)
        guard let memoryKiB = kdf.memoryKiB, let parallelism = kdf.parallelism else {
            throw VaultEncryptionError.kdfParametersOutOfRange
        }
        var passwordBytes = Data(password.precomposedStringWithCanonicalMapping.utf8)
        defer { VaultBytes.wipe(&passwordBytes) }
        do {
            var derived = try Argon2id.derive(
                password: [UInt8](passwordBytes), salt: [UInt8](kdf.salt), timeCost: kdf.iterations,
                memoryKiB: memoryKiB, lanes: parallelism)
            defer { for index in derived.indices { derived[index] = 0 } }
            return SymmetricKey(data: derived)
        } catch {
            throw VaultEncryptionError.kdfParametersOutOfRange
        }
    }

    private func recoveryWrappingKey(_ recovery: RecoveryKey) -> SymmetricKey {
        HKDF<SHA256>.deriveKey(
            inputKeyMaterial: SymmetricKey(data: recovery.entropy), salt: Data(vaultID.utf8),
            info: Data("N62VAULT 1 recovery wrap".utf8), outputByteCount: 32)
    }

    /// Every field of the header that decides what the wrapped key means is authenticated, so a server cannot
    /// move a wrap to another vault or change the parameters without the wrap failing.
    /// That includes the Argon2id costs (`t`, `m`, `p`) next to the algorithm and the salt.
    private var passwordAAD: Data {
        let memory = kdf.memoryKiB.map(String.init) ?? ""
        let lanes = kdf.parallelism.map(String.init) ?? ""
        return Data(
            ("N62VAULT 1\npassword\n\(vaultID)\n\(cipher)\n\(kdf.alg)\n\(kdf.iterations)\n"
                + "\(kdf.salt.base64EncodedString())\n\(memory)\n\(lanes)").utf8)
    }

    private var recoveryAAD: Data { Data("N62VAULT 1\nrecovery\n\(vaultID)\n\(cipher)".utf8) }
}

extension VaultHeader.Wrap {
    var isWellFormed: Bool { nonce.count == 12 && sealed.count == VaultKey.length + VaultCrypto.tagLength }
}
