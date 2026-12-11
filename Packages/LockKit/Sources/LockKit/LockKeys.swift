import Foundation
@preconcurrency import _CryptoExtras

#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif

// MARK: - KDF parameters

/// Password KDF parameters stored in the key file (so they can be raised later without a format change).
///
/// Only PBKDF2-HMAC-SHA256 is implemented. Argon2id (the preferred algorithm in `docs/16`) needs a third-party library that
/// is not available on all targets in verified form; the `alg` field leaves room to add it (or scrypt) later.
public struct KDFParameters: Codable, Sendable, Equatable {
    public static let pbkdf2 = "PBKDF2-HMAC-SHA256"

    public let alg: String
    public let iterations: Int
    public let salt: Data

    public init(alg: String = KDFParameters.pbkdf2, iterations: Int, salt: Data) {
        self.alg = alg
        self.iterations = iterations
        self.salt = salt
    }

    /// Default parameters for new key pairs: 600 000 iterations (OWASP recommendation for PBKDF2-HMAC-SHA256), 16-byte salt.
    public static func standard(random: any LockRandom = SystemLockRandom()) throws -> KDFParameters {
        KDFParameters(iterations: 600_000, salt: try LockBytes.randomData(random, 16))
    }

    func validate(policy: LockPolicy) throws {
        guard alg == KDFParameters.pbkdf2 else { throw LockError.unsupportedKDF(String(alg.prefix(32))) }
        guard (policy.minimumIterations...policy.maximumIterations).contains(iterations), (16...64).contains(salt.count)
        else {
            throw LockError.kdfParametersOutOfRange
        }
    }

    func deriveKey(password: String, policy: LockPolicy) throws -> SymmetricKey {
        try validate(policy: policy)
        // NFC so the same password typed on different platforms yields the same bytes.
        var passwordBytes = Data(password.precomposedStringWithCanonicalMapping.utf8)
        defer { LockBytes.wipe(&passwordBytes) }
        return try lockGuard {
            try KDF.Insecure.PBKDF2.deriveKey(
                from: passwordBytes, salt: salt, using: .sha256, outputByteCount: 32, unsafeUncheckedRounds: iterations)
        }
    }
}

// MARK: - Unlocked key

/// The private key of a vault key pair, in memory. Obtain it from ``LockKeyFile`` (password, recovery key, device cache).
/// Drop it (and every copy) when the vault locks; Swift cannot guarantee zeroing of CryptoKit key storage.
/// `@unchecked Sendable`: the only stored key is an immutable value; swift-crypto on Linux does not declare it `Sendable`.
public final class UnlockedKey: @unchecked Sendable {
    public let kid: String
    let privateKey: Curve25519.KeyAgreement.PrivateKey
    public let publicKey: LockPublicKey

    /// Validates the key ID (it becomes a file name), so no unlocked key with an unusable `kid` can exist.
    init(kid: String, privateKey: Curve25519.KeyAgreement.PrivateKey) throws {
        self.kid = kid
        self.privateKey = privateKey
        self.publicKey = try LockPublicKey(kid: kid, rawRepresentation: privateKey.publicKey.rawRepresentation)
    }

    /// Builds a key from raw bytes without a key file to check against (tests only).
    convenience init(kid: String, rawPrivateKey: Data) throws {
        let key = try lockGuard { try Curve25519.KeyAgreement.PrivateKey(rawRepresentation: rawPrivateKey) }
        try self.init(kid: kid, privateKey: key)
    }

    /// Restores a key from raw bytes cached on the device (Keychain), checking it against the public key in the key file.
    public convenience init(kid: String, rawPrivateKey: Data, matching file: LockKeyFile) throws {
        try file.validateStructure()
        guard file.kid == kid else { throw LockError.keyMismatch(expected: file.kid, supplied: kid) }
        let key = try lockGuard { try Curve25519.KeyAgreement.PrivateKey(rawRepresentation: rawPrivateKey) }
        guard LockBytes.constantTimeEquals(key.publicKey.rawRepresentation, file.publicKey) else {
            throw LockError.invalidKeyFile("private key does not match the public key")
        }
        try self.init(kid: kid, privateKey: key)
    }

    /// Raw private key bytes, for caching in the Keychain (see ``LockDeviceKeyStore``). Callers should wipe the result.
    public var rawPrivateKey: Data {
        // Deep copy: CryptoKit's `rawRepresentation` can alias the key's own storage, and callers (and we) wipe the result.
        Data(Array(privateKey.rawRepresentation))
    }

    func unwrap(_ encKey: Data, kid: String, aad: Data) throws -> Data {
        try LockKeyWrap.open(encKey, with: privateKey, info: LockedFile.hpkeInfo(kid: kid), aad: aad)
    }

    func seal(secretFor successor: LockPublicKey, info: Data, aad: Data) throws -> Data {
        var raw = rawPrivateKey
        defer { LockBytes.wipe(&raw) }
        return try LockKeyWrap.seal(raw, to: successor, info: info, aad: aad)
    }

    /// Decrypts a locked file encrypted for this pair.
    public func decrypt(_ data: Data) throws -> Data {
        try LockedFile.decrypt(data, with: self)
    }
}

enum LockKeyWrap {
    static func seal(_ secret: Data, to key: LockPublicKey, info: Data, aad: Data) throws -> Data {
        try lockGuard {
            let publicKey = try Curve25519.KeyAgreement.PublicKey(rawRepresentation: key.rawRepresentation)
            var sender = try HPKE.Sender(recipientKey: publicKey, ciphersuite: LockedFile.suite, info: info)
            return sender.encapsulatedKey + (try sender.seal(secret, authenticating: aad))
        }
    }

    static func open(
        _ sealed: Data, with key: Curve25519.KeyAgreement.PrivateKey, info: Data, aad: Data
    ) throws -> Data {
        guard sealed.count > 32 else { throw LockError.authenticationFailed }
        do {
            var recipient = try HPKE.Recipient(
                privateKey: key, ciphersuite: LockedFile.suite, info: info, encapsulatedKey: sealed.prefix(32))
            return try recipient.open(sealed.dropFirst(32), authenticating: aad)
        } catch {
            throw LockError.authenticationFailed
        }
    }
}

// MARK: - Key file

/// A key pair file, `.note62/lock-keys/<kid>.json` (see `docs/16`). Contains the public key, the private key wrapped with the
/// password (and optionally with the recovery key), or, for a retired pair, the private key sealed to its successor's public key.
/// Key pairs are never deleted.
public struct LockKeyFile: Codable, Sendable, Equatable {
    public static let currentVersion = 1

    public struct Wrap: Codable, Sendable, Equatable {
        public let nonce: Data
        /// AES-256-GCM ciphertext of the 32-byte private key followed by the 16-byte tag.
        public let ciphertext: Data
    }

    public struct PasswordWrap: Codable, Sendable, Equatable {
        public let kdf: KDFParameters
        public let wrap: Wrap
    }

    public struct Retirement: Codable, Sendable, Equatable {
        public let at: Date
        /// The primary pair that took over.
        public let successor: String
        /// HPKE seal (`enc || ciphertext`) of the private key to the successor's public key.
        public let sealedPrivateKey: Data
    }

    public let version: Int
    public let kid: String
    public let createdAt: Date
    public let publicKey: Data
    public let passwordWrap: PasswordWrap?
    public let recoveryWrap: Wrap?
    public let retired: Retirement?

    public var lockPublicKey: LockPublicKey {
        get throws { try LockPublicKey(kid: kid, rawRepresentation: publicKey) }
    }

    public var isRetired: Bool { retired != nil }
    public var hasRecoveryKey: Bool { recoveryWrap != nil }

    // MARK: Creation

    /// Result of ``create(password:withRecovery:kdf:policy:now:random:)``.
    public struct Created: Sendable {
        public let file: LockKeyFile
        /// Unlocked key, so the app can lock the first note without asking for the password again.
        public let unlocked: UnlockedKey
        /// Shown to the user once; `nil` when no recovery key was requested.
        public let recoveryKey: RecoveryKey?
    }

    /// Creates a new key pair protected by `password` (and optionally a recovery key).
    public static func create(
        password: String,
        withRecovery: Bool = false,
        kdf: KDFParameters? = nil,
        policy: LockPolicy = .standard,
        now: Date = Date(),
        random: any LockRandom = SystemLockRandom()
    ) throws -> Created {
        guard !password.isEmpty else { throw LockError.emptyPassword }
        var secret = try LockBytes.randomData(random, 32)
        defer { LockBytes.wipe(&secret) }
        let privateKey = try lockGuard { try Curve25519.KeyAgreement.PrivateKey(rawRepresentation: secret) }
        let kid = LockBytes.hex(try LockBytes.randomData(random, 16))
        let publicKey = privateKey.publicKey.rawRepresentation
        let parameters = try kdf ?? KDFParameters.standard(random: random)
        let unlocked = try UnlockedKey(kid: kid, privateKey: privateKey)

        let identity = Identity(kid: kid, publicKey: publicKey)
        let passwordWrap = try makePasswordWrap(
            secret: secret, identity: identity, key: parameters.deriveKey(password: password, policy: policy),
            kdf: parameters, random: random)
        var recoveryKey: RecoveryKey?
        var recoveryWrap: Wrap?
        if withRecovery {
            let key = try RecoveryKey.generate(random: random)
            recoveryWrap = try makeRecoveryWrap(secret: secret, identity: identity, key: key, random: random)
            recoveryKey = key
        }
        let file = LockKeyFile(
            version: currentVersion, kid: kid, createdAt: LockKeyFile.wholeSeconds(now), publicKey: publicKey,
            passwordWrap: passwordWrap, recoveryWrap: recoveryWrap, retired: nil)
        return Created(file: file, unlocked: unlocked, recoveryKey: recoveryKey)
    }

    // MARK: Unlocking

    /// Unlocks the private key with the password. Throws ``LockError/wrongPassword`` (also for a tampered file).
    public func unlock(password: String, policy: LockPolicy = .standard) throws -> UnlockedKey {
        try validateStructure()
        guard !password.isEmpty else { throw LockError.emptyPassword }
        if retired != nil { throw LockError.keyRetired(kid) }
        guard let passwordWrap else { throw LockError.invalidKeyFile("no password wrap") }
        let key = try passwordWrap.kdf.deriveKey(password: password, policy: policy)
        let aad = wrapAAD(purpose: "password", extra: kdfDescription(passwordWrap.kdf))
        return try open(passwordWrap.wrap, with: key, aad: aad, failure: .wrongPassword)
    }

    /// Unlocks the private key with the recovery key.
    public func unlock(recoveryKey: RecoveryKey) throws -> UnlockedKey {
        try validateStructure()
        if retired != nil { throw LockError.keyRetired(kid) }
        guard let recoveryWrap else { throw LockError.noRecoveryKey }
        let key = recoveryWrapKey(recoveryKey)
        return try open(
            recoveryWrap, with: key, aad: wrapAAD(purpose: "recovery", extra: ""), failure: .wrongRecoveryKey)
    }

    // MARK: Changes (each returns a new file; the caller writes it, conditionally on the old version)

    /// Changes the password. Only the wrapped private key changes; the public key, the `kid` and all locked files stay valid.
    public func changingPassword(
        from oldPassword: String, to newPassword: String, kdf: KDFParameters? = nil,
        policy: LockPolicy = .standard, random: any LockRandom = SystemLockRandom()
    ) throws -> LockKeyFile {
        let unlocked = try unlock(password: oldPassword, policy: policy)
        return try settingPassword(newPassword, using: unlocked, kdf: kdf, policy: policy, random: random)
    }

    /// Sets a new password after the key was unlocked with the recovery key (forgotten password).
    public func resettingPassword(
        recoveryKey: RecoveryKey, to newPassword: String, kdf: KDFParameters? = nil,
        policy: LockPolicy = .standard, random: any LockRandom = SystemLockRandom()
    ) throws -> LockKeyFile {
        let unlocked = try unlock(recoveryKey: recoveryKey)
        return try settingPassword(newPassword, using: unlocked, kdf: kdf, policy: policy, random: random)
    }

    /// Creates (or replaces) the recovery key. Returns the new file and the key to show to the user once.
    public func settingRecoveryKey(
        using unlocked: UnlockedKey, random: any LockRandom = SystemLockRandom()
    ) throws -> (file: LockKeyFile, recoveryKey: RecoveryKey) {
        try requireOwner(unlocked)
        var secret = unlocked.rawPrivateKey
        defer { LockBytes.wipe(&secret) }
        let key = try RecoveryKey.generate(random: random)
        let wrap = try LockKeyFile.makeRecoveryWrap(
            secret: secret, identity: Identity(kid: kid, publicKey: publicKey), key: key, random: random)
        return (replacing(recoveryWrap: .some(wrap)), key)
    }

    /// Retires this pair after its files were migrated to `successor` (the new primary pair). The private key is sealed to the
    /// successor's public key (so one password opens everything) and the password and recovery wraps are dropped.
    /// The file is **kept**: other devices may still hold history encrypted for this `kid`.
    public func retiring(
        using unlocked: UnlockedKey, successor: LockPublicKey, at date: Date = Date()
    ) throws -> LockKeyFile {
        try requireOwner(unlocked)
        guard successor.kid != kid else { throw LockError.invalidKeyFile("a pair cannot succeed itself") }
        let sealed = try unlocked.seal(
            secretFor: successor, info: retirementInfo(successor: successor.kid),
            aad: wrapAAD(purpose: "retired", extra: ""))
        return LockKeyFile(
            version: version, kid: kid, createdAt: createdAt, publicKey: publicKey, passwordWrap: nil,
            recoveryWrap: nil,
            retired: Retirement(at: LockKeyFile.wholeSeconds(date), successor: successor.kid, sealedPrivateKey: sealed))
    }

    // MARK: Internals

    private func settingPassword(
        _ newPassword: String, using unlocked: UnlockedKey, kdf: KDFParameters?, policy: LockPolicy,
        random: any LockRandom
    ) throws -> LockKeyFile {
        guard !newPassword.isEmpty else { throw LockError.emptyPassword }
        var secret = unlocked.rawPrivateKey
        defer { LockBytes.wipe(&secret) }
        let parameters = try kdf ?? KDFParameters.standard(random: random)
        let wrap = try LockKeyFile.makePasswordWrap(
            secret: secret, identity: Identity(kid: kid, publicKey: publicKey),
            key: parameters.deriveKey(password: newPassword, policy: policy), kdf: parameters, random: random)
        return replacing(passwordWrap: .some(wrap))
    }

    private func replacing(passwordWrap: PasswordWrap?? = nil, recoveryWrap: Wrap?? = nil) -> LockKeyFile {
        LockKeyFile(
            version: version, kid: kid, createdAt: createdAt, publicKey: publicKey,
            passwordWrap: passwordWrap ?? self.passwordWrap, recoveryWrap: recoveryWrap ?? self.recoveryWrap,
            retired: retired)
    }

    /// The JSON date format has second resolution; keep in-memory values equal to what is read back.
    static func wholeSeconds(_ date: Date) -> Date {
        Date(timeIntervalSince1970: date.timeIntervalSince1970.rounded(.down))
    }

    func requireOwner(_ unlocked: UnlockedKey) throws {
        guard unlocked.kid == kid, LockBytes.constantTimeEquals(unlocked.publicKey.rawRepresentation, publicKey) else {
            throw LockError.keyMismatch(expected: kid, supplied: unlocked.kid)
        }
        if retired != nil { throw LockError.keyRetired(kid) }
    }

    func validateStructure() throws {
        guard version == LockKeyFile.currentVersion else {
            throw LockError.invalidKeyFile("unsupported version \(version)")
        }
        guard LockBytes.isValidKeyID(kid) else { throw LockError.invalidKeyID }
        guard publicKey.count == 32 else { throw LockError.invalidKeyFile("public key length") }
        _ = try lockGuard { try Curve25519.KeyAgreement.PublicKey(rawRepresentation: publicKey) }
        if let retired {
            guard LockBytes.isValidKeyID(retired.successor) else { throw LockError.invalidKeyID }
        }
    }

    /// Unlocks a retired file with the already unlocked private key of its successor.
    func unlock(withSuccessor successor: UnlockedKey) throws -> UnlockedKey {
        try validateStructure()
        guard let retired, retired.successor == successor.kid else { throw LockError.keyUnavailable(kid) }
        var raw = try LockKeyWrap.open(
            retired.sealedPrivateKey, with: successor.privateKey,
            info: retirementInfo(successor: successor.kid), aad: wrapAAD(purpose: "retired", extra: ""))
        defer { LockBytes.wipe(&raw) }
        return try UnlockedKey(kid: kid, rawPrivateKey: raw, matching: self)
    }

    private func open(_ wrap: Wrap, with key: SymmetricKey, aad: Data, failure: LockError) throws -> UnlockedKey {
        guard wrap.nonce.count == 12, wrap.ciphertext.count == 32 + LockedFile.tagLength else {
            throw LockError.invalidKeyFile("wrap length")
        }
        var raw: Data
        do {
            let box = try AES.GCM.SealedBox(
                nonce: AES.GCM.Nonce(data: wrap.nonce), ciphertext: wrap.ciphertext.dropLast(LockedFile.tagLength),
                tag: wrap.ciphertext.suffix(LockedFile.tagLength))
            raw = try AES.GCM.open(box, using: key, authenticating: aad)
        } catch {
            throw failure
        }
        defer { LockBytes.wipe(&raw) }
        return try UnlockedKey(kid: kid, rawPrivateKey: raw, matching: self)
    }

    private func wrapAAD(purpose: String, extra: String) -> Data {
        LockKeyFile.wrapAAD(kid: kid, publicKey: publicKey, purpose: purpose, extra: extra)
    }

    private func kdfDescription(_ kdf: KDFParameters) -> String {
        LockKeyFile.kdfDescription(kdf)
    }

    private func retirementInfo(successor: String) -> Data {
        Data("N62LOCK-KEY 1\nretired\n\(kid)\n\(successor)".utf8)
    }

    private func recoveryWrapKey(_ recoveryKey: RecoveryKey) -> SymmetricKey {
        LockKeyFile.recoveryWrapKey(recoveryKey, kid: kid)
    }

    static func wrapAAD(kid: String, publicKey: Data, purpose: String, extra: String) -> Data {
        Data("N62LOCK-KEY 1\n\(purpose)\n\(kid)\n\(publicKey.base64EncodedString())\n\(extra)".utf8)
    }

    static func kdfDescription(_ kdf: KDFParameters) -> String {
        "\(kdf.alg)\n\(kdf.iterations)\n\(kdf.salt.base64EncodedString())"
    }

    static func recoveryWrapKey(_ recoveryKey: RecoveryKey, kid: String) -> SymmetricKey {
        HKDF<SHA256>.deriveKey(
            inputKeyMaterial: SymmetricKey(data: recoveryKey.entropy), salt: Data(kid.utf8),
            info: Data("N62LOCK-KEY 1 recovery".utf8), outputByteCount: 32)
    }

    /// What the wraps of one key pair are bound to.
    struct Identity {
        let kid: String
        let publicKey: Data
    }

    /// `key` is the password-derived wrapping key (`kdf.deriveKey`).
    static func makePasswordWrap(
        secret: Data, identity: Identity, key: SymmetricKey, kdf: KDFParameters, random: any LockRandom
    ) throws -> PasswordWrap {
        let aad = wrapAAD(
            kid: identity.kid, publicKey: identity.publicKey, purpose: "password", extra: kdfDescription(kdf))
        return PasswordWrap(kdf: kdf, wrap: try seal(secret, with: key, aad: aad, random: random))
    }

    static func makeRecoveryWrap(
        secret: Data, identity: Identity, key: RecoveryKey, random: any LockRandom
    ) throws -> Wrap {
        try seal(
            secret, with: recoveryWrapKey(key, kid: identity.kid),
            aad: wrapAAD(kid: identity.kid, publicKey: identity.publicKey, purpose: "recovery", extra: ""),
            random: random)
    }

    private static func seal(_ secret: Data, with key: SymmetricKey, aad: Data, random: any LockRandom) throws -> Wrap {
        let nonce = try LockBytes.randomData(random, 12)
        let sealed = try lockGuard {
            try AES.GCM.seal(secret, using: key, nonce: AES.GCM.Nonce(data: nonce), authenticating: aad)
        }
        // `Data(Array(...))`: a fresh zero-based buffer (CryptoKit hands out slices whose indices do not start at 0).
        return Wrap(nonce: nonce, ciphertext: Data(Array(sealed.ciphertext + sealed.tag)))
    }
}

extension LockKeyFile {
    private enum CodingKeys: String, CodingKey {
        case version, kid, createdAt, publicKey, passwordWrap, recoveryWrap, retired
    }

    /// Decoding validates the structure (key ID, public key, version, successor), so an invalid file never exists in memory.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            version: try container.decode(Int.self, forKey: .version),
            kid: try container.decode(String.self, forKey: .kid),
            createdAt: try container.decode(Date.self, forKey: .createdAt),
            publicKey: try container.decode(Data.self, forKey: .publicKey),
            passwordWrap: try container.decodeIfPresent(PasswordWrap.self, forKey: .passwordWrap),
            recoveryWrap: try container.decodeIfPresent(Wrap.self, forKey: .recoveryWrap),
            retired: try container.decodeIfPresent(Retirement.self, forKey: .retired))
        try validateStructure()
    }
}
