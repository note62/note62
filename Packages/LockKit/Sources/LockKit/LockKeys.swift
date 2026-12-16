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
/// `alg` is `Argon2id` (RFC 9106 version 1.3; every new key pair, see ``standard(random:)``) or `PBKDF2-HMAC-SHA256`
/// (read-only compatibility with files written before Argon2id; new files never use it). `iterations` is the Argon2 pass
/// count `t` for `Argon2id` and the PBKDF2 round count for PBKDF2. `memoryKiB` (`m`) and `parallelism` (`p`, lanes) belong to
/// Argon2id only and are absent for PBKDF2. All fields, including these, are bound into the AAD of the wrapped private key.
public struct KDFParameters: Codable, Sendable, Equatable {
    public static let pbkdf2 = "PBKDF2-HMAC-SHA256"
    public static let argon2id = "Argon2id"

    public let alg: String
    public let iterations: Int
    public let salt: Data
    public let memoryKiB: Int?
    public let parallelism: Int?

    /// PBKDF2 (the default `alg`, kept for reading old files and for tests) or, with `alg: KDFParameters.argon2id`,
    /// Argon2id with `memoryKiB` and `parallelism`.
    public init(
        alg: String = KDFParameters.pbkdf2, iterations: Int, salt: Data, memoryKiB: Int? = nil, parallelism: Int? = nil
    ) {
        self.alg = alg
        self.iterations = iterations
        self.salt = salt
        self.memoryKiB = memoryKiB
        self.parallelism = parallelism
    }

    /// Argon2id with explicit costs.
    public static func argon2id(timeCost: Int, memoryKiB: Int, parallelism: Int, salt: Data) -> KDFParameters {
        KDFParameters(
            alg: argon2id, iterations: timeCost, salt: salt, memoryKiB: memoryKiB, parallelism: parallelism)
    }

    /// Default parameters for new key pairs: Argon2id, 64 MiB, 3 passes, 1 lane, 16-byte salt.
    ///
    /// This is RFC 9106 section 4 ("second recommended option": t = 3, m = 64 MiB) with one lane. Our build computes lanes
    /// one after another, so extra lanes would only give an attacker with many cores a speed-up over us; OWASP also
    /// recommends p = 1. About 0.2 to 0.4 s on a Mac, well within the memory of every supported iPhone.
    public static func standard(random: any LockRandom = SystemLockRandom()) throws -> KDFParameters {
        .argon2id(timeCost: 3, memoryKiB: 65_536, parallelism: 1, salt: try LockBytes.randomData(random, 16))
    }

    func validate(policy: LockPolicy) throws {
        guard (16...64).contains(salt.count) else { throw LockError.kdfParametersOutOfRange }
        switch alg {
        case KDFParameters.pbkdf2:
            guard memoryKiB == nil, parallelism == nil,
                (policy.minimumIterations...policy.maximumIterations).contains(iterations)
            else { throw LockError.kdfParametersOutOfRange }
        case KDFParameters.argon2id:
            guard let memoryKiB, let parallelism,
                (policy.minimumTimeCost...policy.maximumTimeCost).contains(iterations),
                (policy.minimumMemoryKiB...policy.maximumMemoryKiB).contains(memoryKiB),
                (1...policy.maximumParallelism).contains(parallelism), memoryKiB >= 8 * parallelism
            else { throw LockError.kdfParametersOutOfRange }
        default:
            throw LockError.unsupportedKDF(String(alg.prefix(32)))
        }
    }

    func deriveKey(password: String, policy: LockPolicy) throws -> SymmetricKey {
        try validate(policy: policy)
        // NFC so the same password typed on different platforms yields the same bytes.
        var passwordBytes = Data(password.precomposedStringWithCanonicalMapping.utf8)
        defer { LockBytes.wipe(&passwordBytes) }
        if alg == KDFParameters.argon2id, let memoryKiB, let parallelism {
            var derived = try Argon2id.derive(
                password: [UInt8](passwordBytes), salt: [UInt8](salt), timeCost: iterations, memoryKiB: memoryKiB,
                lanes: parallelism)
            defer { for index in derived.indices { derived[index] = 0 } }
            return SymmetricKey(data: derived)
        }
        return try lockGuard {
            try KDF.Insecure.PBKDF2.deriveKey(
                from: passwordBytes, salt: salt, using: .sha256, outputByteCount: 32, unsafeUncheckedRounds: iterations)
        }
    }
}

// MARK: - Unlocked key

/// The private key of a vault key pair, in memory. Obtain it from ``LockKeyFile`` (password, recovery key, device cache).
/// Drop it (and every copy) when the vault locks: the 32 secret bytes live in ``SecretBytes`` and are overwritten with zeros
/// when the key is released. Swift cannot guarantee zeroing of CryptoKit key storage.
/// `@unchecked Sendable`: the only stored values are immutable (`SecretBytes`, `String`, enums); swift-crypto on Linux does not
/// declare its key types `Sendable`, which is why the key objects are rebuilt from the 32 secret bytes on use.
public final class UnlockedKey: @unchecked Sendable {
    public let kid: String
    public let suite: LockKeySuite
    /// 32 bytes: the X25519 private key, or the X-Wing seed.
    let secret: SecretBytes
    public let publicKey: LockPublicKey

    /// Validates the key ID (it becomes a file name), so no unlocked key with an unusable `kid` can exist.
    /// Throws ``LockError/hybridUnsupported`` for a hybrid key on a device without X-Wing.
    init(kid: String, suite: LockKeySuite, secret: Data, released: (@Sendable ([UInt8]) -> Void)? = nil) throws {
        self.kid = kid
        self.suite = suite
        self.secret = SecretBytes(secret, released: released)
        let raw: Data
        switch suite {
        case .classical:
            raw = try lockGuard {
                try Curve25519.KeyAgreement.PrivateKey(rawRepresentation: secret).publicKey.rawRepresentation
            }
        case .hybrid:
            raw = try lockGuard { try HybridBackend.publicKey(seed: secret) }
        }
        self.publicKey = try LockPublicKey(kid: kid, suite: suite, rawRepresentation: raw)
    }

    /// Builds a classical key from raw bytes without a key file to check against (tests only).
    convenience init(kid: String, rawPrivateKey: Data) throws {
        try self.init(kid: kid, suite: .classical, secret: rawPrivateKey)
    }

    /// Restores a key from raw bytes cached on the device (Keychain), checking it against the public key in the key file.
    public convenience init(kid: String, rawPrivateKey: Data, matching file: LockKeyFile) throws {
        try file.validateStructure()
        guard file.kid == kid else { throw LockError.keyMismatch(expected: file.kid, supplied: kid) }
        try self.init(kid: kid, suite: file.suite, secret: rawPrivateKey)
        guard LockBytes.constantTimeEquals(publicKey.rawRepresentation, file.publicKey) else {
            throw LockError.invalidKeyFile("private key does not match the public key")
        }
    }

    /// Raw private key bytes (32), for caching in the Keychain (see ``LockDeviceKeyStore``). Callers should wipe the result.
    public var rawPrivateKey: Data {
        // A copy: callers (and we) wipe the result, and it must not alias the stored secret.
        secret.withBytes { Data(Array($0)) }
    }

    func unwrap(_ parsed: LockedFile.Parsed, aad: Data) throws -> Data {
        // The suite of a file is bound into the HPKE info, but a mismatch is also caught here for a clear failure.
        guard parsed.suite == suite else { throw LockError.authenticationFailed }
        return try LockKeyWrap.open(
            parsed.encKey, with: self, info: LockedFile.hpkeInfo(kid: parsed.kid, suite: suite), aad: aad)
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

// MARK: - Key file

/// A key pair file, `.note62/lock-keys/<kid>.json` (see `docs/16`). Contains the public key, the private key wrapped with the
/// password (and optionally with the recovery key), or, for a retired pair, the private key sealed to its successor's public key.
/// Key pairs are never deleted.
public struct LockKeyFile: Codable, Sendable, Equatable {
    /// Newest key file version: 1 is the classical X25519 pair, 2 the hybrid (X-Wing) pair with the `suite` field.
    public static let currentVersion = 2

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
    /// The suite of this pair, fixed for its whole life (version 1 files are always classical).
    public let suite: LockKeySuite
    public let createdAt: Date
    public let publicKey: Data
    public let passwordWrap: PasswordWrap?
    public let recoveryWrap: Wrap?
    public let retired: Retirement?

    /// Memberwise initializer (the version is explicit so tests can build files of other versions).
    init(
        version: Int, kid: String, suite: LockKeySuite = .classical, createdAt: Date, publicKey: Data,
        passwordWrap: PasswordWrap?, recoveryWrap: Wrap?, retired: Retirement?
    ) {
        self.version = version
        self.kid = kid
        self.suite = suite
        self.createdAt = createdAt
        self.publicKey = publicKey
        self.passwordWrap = passwordWrap
        self.recoveryWrap = recoveryWrap
        self.retired = retired
    }

    public var lockPublicKey: LockPublicKey {
        get throws { try LockPublicKey(kid: kid, suite: suite, rawRepresentation: publicKey) }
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
    ///
    /// `suite` defaults to the hybrid post-quantum suite. On a device that cannot do it this throws
    /// ``LockError/hybridUnsupported``; it never falls back to ``LockKeySuite/classical``, which has to be asked for.
    public static func create(
        password: String,
        suite: LockKeySuite = .hybrid,
        withRecovery: Bool = false,
        kdf: KDFParameters? = nil,
        policy: LockPolicy = .standard,
        now: Date = Date(),
        random: any LockRandom = SystemLockRandom()
    ) throws -> Created {
        guard !password.isEmpty else { throw LockError.emptyPassword }
        try suite.requireSupport()
        var secret = try LockBytes.randomData(random, 32)
        defer { LockBytes.wipe(&secret) }
        let kid = LockBytes.hex(try LockBytes.randomData(random, 16))
        let parameters = try kdf ?? KDFParameters.standard(random: random)
        let unlocked = try UnlockedKey(kid: kid, suite: suite, secret: secret)
        let publicKey = unlocked.publicKey.rawRepresentation

        let identity = Identity(kid: kid, publicKey: publicKey, suite: suite)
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
            suite: suite, kid: kid, createdAt: LockKeyFile.wholeSeconds(now), publicKey: publicKey,
            passwordWrap: passwordWrap, recoveryWrap: recoveryWrap, retired: nil)
        return Created(file: file, unlocked: unlocked, recoveryKey: recoveryKey)
    }

    // MARK: Unlocking

    /// Unlocks the private key with the password. Throws ``LockError/wrongPassword`` (also for a tampered file).
    public func unlock(password: String, policy: LockPolicy = .standard) throws -> UnlockedKey {
        try validateStructure()
        guard !password.isEmpty else { throw LockError.emptyPassword }
        try suite.requireSupport()
        if retired != nil { throw LockError.keyRetired(kid) }
        guard let passwordWrap else { throw LockError.invalidKeyFile("no password wrap") }
        let key = try passwordWrap.kdf.deriveKey(password: password, policy: policy)
        let aad = wrapAAD(purpose: "password", extra: kdfDescription(passwordWrap.kdf))
        return try open(passwordWrap.wrap, with: key, aad: aad, failure: .wrongPassword)
    }

    /// Unlocks the private key with the recovery key.
    public func unlock(recoveryKey: RecoveryKey) throws -> UnlockedKey {
        try validateStructure()
        try suite.requireSupport()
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
            secret: secret, identity: Identity(kid: kid, publicKey: publicKey, suite: suite), key: key, random: random)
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
        // The private key of a hybrid pair must not end up protected by the X25519 key of a classical successor.
        if suite == .hybrid && successor.suite == .classical { throw LockError.downgradeRefused }
        let sealed = try unlocked.seal(
            secretFor: successor, info: retirementInfo(successor: successor.kid),
            aad: wrapAAD(purpose: "retired", extra: ""))
        return LockKeyFile(
            suite: suite, kid: kid, createdAt: createdAt, publicKey: publicKey, passwordWrap: nil,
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
            secret: secret, identity: Identity(kid: kid, publicKey: publicKey, suite: suite),
            key: parameters.deriveKey(password: newPassword, policy: policy), kdf: parameters, random: random)
        return replacing(passwordWrap: .some(wrap))
    }

    private func replacing(passwordWrap: PasswordWrap?? = nil, recoveryWrap: Wrap?? = nil) -> LockKeyFile {
        LockKeyFile(
            suite: suite, kid: kid, createdAt: createdAt, publicKey: publicKey,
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
        guard version == suite.keyFileVersion else {
            throw LockError.invalidKeyFile("unsupported version \(version)")
        }
        guard LockBytes.isValidKeyID(kid) else { throw LockError.invalidKeyID }
        guard publicKey.count == suite.publicKeyLength else { throw LockError.invalidKeyFile("public key length") }
        switch suite {
        case .classical: _ = try lockGuard { try Curve25519.KeyAgreement.PublicKey(rawRepresentation: publicKey) }
        case .hybrid: try lockGuard { try HybridBackend.validate(publicKey: publicKey) }
        }
        if let retired {
            guard LockBytes.isValidKeyID(retired.successor) else { throw LockError.invalidKeyID }
        }
    }

    /// Unlocks a retired file with the already unlocked private key of its successor.
    func unlock(withSuccessor successor: UnlockedKey) throws -> UnlockedKey {
        try validateStructure()
        guard let retired, retired.successor == successor.kid else { throw LockError.keyUnavailable(kid) }
        var raw = try LockKeyWrap.open(
            retired.sealedPrivateKey, with: successor,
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
        LockKeyFile.wrapAAD(kid: kid, publicKey: publicKey, purpose: purpose, extra: extra, suite: suite)
    }

    private func kdfDescription(_ kdf: KDFParameters) -> String {
        LockKeyFile.kdfDescription(kdf)
    }

    private func retirementInfo(successor: String) -> Data {
        Data("N62LOCK-KEY \(suite.keyFileVersion)\nretired\n\(kid)\n\(successor)".utf8)
    }

    private func recoveryWrapKey(_ recoveryKey: RecoveryKey) -> SymmetricKey {
        LockKeyFile.recoveryWrapKey(recoveryKey, kid: kid, suite: suite)
    }

    /// The header line carries the key file version, so wraps of a pair cannot be moved between suites.
    static func wrapAAD(
        kid: String, publicKey: Data, purpose: String, extra: String, suite: LockKeySuite = .classical
    ) -> Data {
        Data(
            "N62LOCK-KEY \(suite.keyFileVersion)\n\(purpose)\n\(kid)\n\(publicKey.base64EncodedString())\n\(extra)".utf8
        )
    }

    static func kdfDescription(_ kdf: KDFParameters) -> String {
        let base = "\(kdf.alg)\n\(kdf.iterations)\n\(kdf.salt.base64EncodedString())"
        // PBKDF2 files keep their original description (they were written before the memory fields existed).
        guard let memoryKiB = kdf.memoryKiB, let parallelism = kdf.parallelism else { return base }
        return "\(base)\n\(memoryKiB)\n\(parallelism)"
    }

    static func recoveryWrapKey(
        _ recoveryKey: RecoveryKey, kid: String, suite: LockKeySuite = .classical
    ) -> SymmetricKey {
        HKDF<SHA256>.deriveKey(
            inputKeyMaterial: SymmetricKey(data: recoveryKey.entropy), salt: Data(kid.utf8),
            info: Data("N62LOCK-KEY \(suite.keyFileVersion) recovery".utf8), outputByteCount: 32)
    }

    /// What the wraps of one key pair are bound to.
    struct Identity {
        let kid: String
        let publicKey: Data
        let suite: LockKeySuite

        init(kid: String, publicKey: Data, suite: LockKeySuite = .classical) {
            self.kid = kid
            self.publicKey = publicKey
            self.suite = suite
        }
    }

    /// `key` is the password-derived wrapping key (`kdf.deriveKey`).
    static func makePasswordWrap(
        secret: Data, identity: Identity, key: SymmetricKey, kdf: KDFParameters, random: any LockRandom
    ) throws -> PasswordWrap {
        let aad = wrapAAD(
            kid: identity.kid, publicKey: identity.publicKey, purpose: "password", extra: kdfDescription(kdf),
            suite: identity.suite)
        return PasswordWrap(kdf: kdf, wrap: try seal(secret, with: key, aad: aad, random: random))
    }

    static func makeRecoveryWrap(
        secret: Data, identity: Identity, key: RecoveryKey, random: any LockRandom
    ) throws -> Wrap {
        try seal(
            secret, with: recoveryWrapKey(key, kid: identity.kid, suite: identity.suite),
            aad: wrapAAD(
                kid: identity.kid, publicKey: identity.publicKey, purpose: "recovery", extra: "", suite: identity.suite),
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
        case version, kid, suite, createdAt, publicKey, passwordWrap, recoveryWrap, retired
    }

    /// Initializer for a valid file: the version follows from the suite.
    init(
        suite: LockKeySuite, kid: String, createdAt: Date, publicKey: Data, passwordWrap: PasswordWrap?,
        recoveryWrap: Wrap?, retired: Retirement?
    ) {
        self.init(
            version: suite.keyFileVersion, kid: kid, suite: suite, createdAt: createdAt, publicKey: publicKey,
            passwordWrap: passwordWrap, recoveryWrap: recoveryWrap, retired: retired)
    }

    /// Decoding validates the structure (key ID, public key, version, successor), so an invalid file never exists in memory.
    /// Version 1 has no `suite` field and is classical; version 2 must say `XWING-MLKEM768-X25519`. Any other version or suite
    /// (a file from a newer build) is a typed error, not a guess.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let version = try container.decode(Int.self, forKey: .version)
        let suiteName = try container.decodeIfPresent(String.self, forKey: .suite)
        let suite: LockKeySuite
        switch (version, suiteName) {
        case (1, nil): suite = .classical
        case (2, LockKeySuite.hybrid.rawValue?): suite = .hybrid
        default: throw LockError.invalidKeyFile("unsupported version \(version)")
        }
        self.init(
            suite: suite,
            kid: try container.decode(String.self, forKey: .kid),
            createdAt: try container.decode(Date.self, forKey: .createdAt),
            publicKey: try container.decode(Data.self, forKey: .publicKey),
            passwordWrap: try container.decodeIfPresent(PasswordWrap.self, forKey: .passwordWrap),
            recoveryWrap: try container.decodeIfPresent(Wrap.self, forKey: .recoveryWrap),
            retired: try container.decodeIfPresent(Retirement.self, forKey: .retired))
        try validateStructure()
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(version, forKey: .version)
        try container.encode(kid, forKey: .kid)
        if suite != .classical { try container.encode(suite.rawValue, forKey: .suite) }
        try container.encode(createdAt, forKey: .createdAt)
        try container.encode(publicKey, forKey: .publicKey)
        try container.encodeIfPresent(passwordWrap, forKey: .passwordWrap)
        try container.encodeIfPresent(recoveryWrap, forKey: .recoveryWrap)
        try container.encodeIfPresent(retired, forKey: .retired)
    }
}
