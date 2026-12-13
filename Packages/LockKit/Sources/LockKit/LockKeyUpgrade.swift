import Foundation

extension LockKeyFile {
    /// Result of ``upgradingToHybrid(using:password:withRecovery:kdf:policy:now:random:)``: the new pair, the retired old one,
    /// and the writes to do, in the only order that is safe to interrupt.
    public struct Upgrade: Sendable {
        /// One write of the move. Every step leaves the vault readable with the password (or recovery key) of the pair, so a
        /// crash between two steps loses nothing, and doing the remaining steps again finishes the move.
        public enum Step: Sendable, Equatable {
            /// Save the new hybrid key file. Nothing points at it yet.
            case saveHybridKeyFile(LockKeyFile)
            /// Switch `.note62/locked.json` to the hybrid pair: new locked files use it; the old pair is still
            /// password-wrapped and opens the files that have not moved yet.
            case switchPrimary(LockedIndex)
            /// Only now retire the old pair: replace its key file (same `kid`) with the one whose private key is sealed to the
            /// hybrid pair. Retiring earlier would make the old pair depend on a hybrid pair no index points to.
            case retireOldKeyFile(LockKeyFile)
            /// Re-wrap every locked file of the old pair with ``LockSession/migrate(_:)``; the caller walks the vault. Each
            /// file is written atomically and ``LockSession/migrate(_:)`` accepts a file that already moved, so it can run again.
            case rewrapLockedFiles(from: String, to: String)
        }

        /// The new hybrid pair (key file, unlocked key, optional recovery key). It becomes the primary pair.
        public let hybrid: Created
        /// The old classical pair, retired: its private key is sealed to the hybrid pair, so one password opens both.
        public let retired: LockKeyFile
        /// The writes, in the order to do them.
        public let steps: [Step]

        /// Does the key-file steps (everything but ``Step/rewrapLockedFiles(from:to:)``) against `storage`, atomically per file.
        public func perform(_ step: Step, in storage: LockKeyStorage) throws {
            switch step {
            case .saveHybridKeyFile(let file), .retireOldKeyFile(let file): try storage.save(file)
            case .switchPrimary(let index): try storage.save(index)
            case .rewrapLockedFiles: break
            }
        }
    }

    /// Prepares the move of a vault from this classical pair to a new hybrid (post-quantum) pair, after the user unlocked this
    /// pair. Nothing is written; the caller performs ``Upgrade/steps`` in order (``Upgrade/perform(_:in:)`` does the key-file
    /// ones): save the hybrid key file, switch `.note62/locked.json` to it, retire the old key file, re-wrap the locked files
    /// (`migrate` changes only `kid`, `wrap` and `encKey`; the ciphertext is untouched). A crash after any step loses no key.
    /// Old pairs are never deleted (see `docs/16`).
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
        let index = try LockedIndex(primaryKid: hybrid.file.kid)
        return Upgrade(
            hybrid: hybrid, retired: retired,
            steps: [
                .saveHybridKeyFile(hybrid.file), .switchPrimary(index), .retireOldKeyFile(retired),
                .rewrapLockedFiles(from: kid, to: hybrid.file.kid),
            ])
    }
}
