import Foundation

extension LockKeyFile {
    /// Result of ``upgradingToHybrid(using:password:withRecovery:kdf:policy:now:random:)``.
    public struct Upgrade: Sendable {
        /// The new hybrid pair (key file, unlocked key, optional recovery key). It becomes the primary pair.
        public let hybrid: Created
        /// The old classical pair, retired: its private key is sealed to the hybrid pair, so one password opens both.
        public let retired: LockKeyFile
    }

    /// Prepares the move of a vault from this classical pair to a new hybrid (post-quantum) pair, after the user unlocked this
    /// pair. Nothing is written; the caller does the rest, in this order, so that a crash in between never loses access:
    ///
    /// 1. save `hybrid.file`, then `retired` (replaces the old key file; both stay for ever, see `docs/16`),
    /// 2. point `.note62/locked.json` at the hybrid pair (``LockedIndex``),
    /// 3. re-wrap every locked file of the old pair with ``LockSession/migrate(_:)`` (a session of the hybrid key and both key
    ///    files), which changes only `kid`, `wrap` and `encKey`; the ciphertext is untouched.
    ///
    /// Copies of the locked files that live elsewhere (the server, backups, version history) keep the classical wrap, and
    /// their data keys stay exposed to a future quantum attacker; only encrypting the content again would change that, and
    /// it would not help for copies the attacker already holds.
    ///
    /// Throws ``LockError/hybridUnsupported`` on a device without X-Wing and ``LockError/invalidKeyFile(_:)`` when this pair is
    /// already hybrid. `password` is the password of the new pair (normally the same one the user just typed).
    public func upgradingToHybrid(
        using unlocked: UnlockedKey,
        password: String,
        withRecovery: Bool = false,
        kdf: KDFParameters? = nil,
        policy: LockPolicy = .standard,
        now: Date = Date(),
        random: any LockRandom = SystemLockRandom()
    ) throws -> Upgrade {
        try requireOwner(unlocked)
        guard suite == .classical else { throw LockError.invalidKeyFile("the pair is already hybrid") }
        let hybrid = try LockKeyFile.create(
            password: password, suite: .hybrid, withRecovery: withRecovery, kdf: kdf, policy: policy, now: now,
            random: random)
        let retired = try retiring(using: unlocked, successor: hybrid.file.lockPublicKey, at: now)
        return Upgrade(hybrid: hybrid, retired: retired)
    }
}
