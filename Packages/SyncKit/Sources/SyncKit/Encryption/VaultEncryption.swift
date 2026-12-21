import Foundation
import LockKit

/// Setting up, opening and maintaining an encrypted vault on a remote store (`docs/adr/0007-sifrovani-vaultu.md`).
/// Nothing here writes to the remote store before the password (or key) is verified, and a wrong password changes
/// nothing: no file, no header.
public enum VaultEncryption {
    /// What a remote store is, as far as encryption goes.
    public enum RemoteState: Sendable, Equatable {
        /// An encrypted vault; `version` is the version of the header file (for conditional writes).
        case encrypted(VaultHeader, version: String)
        /// No header: a plain vault, or a store with nothing in it.
        case plain(isEmpty: Bool)
    }

    /// An opened vault: the adapter to hand to the engine and the key (to keep in a ``VaultKeyStore``).
    public struct Unlocked: Sendable {
        public let adapter: EncryptedSyncAdapter
        public let key: VaultKey
        /// Only after ``create(on:password:withRecoveryKey:configuration:)``: show it to the user once.
        public let recoveryKey: RecoveryKey?
    }

    public static func inspect(_ adapter: any SyncAdapter) async throws -> RemoteState {
        if let file = try await readHeaderFile(adapter) {
            return .encrypted(try VaultHeader.parse(file.data), version: file.info.version)
        }
        return .plain(isEmpty: SyncedMetadata.content(of: try await adapter.list(since: nil)).isEmpty)
    }

    /// A new encrypted vault that is not stored anywhere yet: the header and the key it belongs to.
    public struct NewVault: Sendable {
        public let header: VaultHeader
        public let key: VaultKey
        /// Show it to the user once; it is never stored by this type.
        public let recoveryKey: RecoveryKey?
        /// The 24 words of ``recoveryKey``.
        public var recoveryPhrase: String? { recoveryKey?.phrase }
    }

    /// Makes the key and the header of a new vault without touching any store (`note62d encryption init` keeps them
    /// on the server, ``create(on:password:withRecoveryKey:configuration:)`` writes the header to a remote store).
    public static func makeVault(
        password: String, withRecoveryKey: Bool = true, configuration: VaultEncryptionConfiguration = .standard
    ) throws -> NewVault {
        guard !password.isEmpty else { throw VaultEncryptionError.emptyPassword }
        let random = configuration.random
        let key = try VaultKey.generate(random: random)
        let recovery = withRecoveryKey ? try RecoveryKey.generate(random: random) : nil
        let header = try VaultHeader.make(
            key: key, vaultID: Base64URL.encode(try bytes(random, 16)), password: password,
            kdf: configuration.passwordKDF(salt: try bytes(random, 16)), passwordNonce: try bytes(random, 12),
            recovery: try recovery.map { ($0, try bytes(random, 12)) }, policy: configuration.policy)
        return NewVault(header: header, key: key, recoveryKey: recovery)
    }

    /// The header of an existing vault with the key wrapped by a new password and a new recovery key, for the owner
    /// of a server that holds the key (`note62d encryption password`). The vault key stays, so the data and the
    /// devices that hold the key are untouched. `header` and `key` must belong together.
    public static func rewrapped(
        _ header: VaultHeader, key: VaultKey, newPassword: String,
        configuration: VaultEncryptionConfiguration = .standard
    ) throws -> NewVault {
        guard header.matches(key) else { throw VaultEncryptionError.keyDoesNotMatch }
        guard !newPassword.isEmpty else { throw VaultEncryptionError.emptyPassword }
        var updated = header
        let kdf = configuration.passwordKDF(salt: try bytes(configuration.random, 16))
        try updated.setPassword(
            newPassword, for: key, nonce: try bytes(configuration.random, 12), kdf: kdf, policy: configuration.policy)
        let recovery = try RecoveryKey.generate(random: configuration.random)
        try updated.setRecovery(recovery, for: key, nonce: try bytes(configuration.random, 12))
        return NewVault(header: updated, key: key, recoveryKey: recovery)
    }

    /// Turns the (empty) remote store into an encrypted vault. The header is written with `createOnly`, so two
    /// devices that set it up at the same time cannot both succeed (where the server honors conditions).
    public static func create(
        on adapter: any SyncAdapter, password: String, withRecoveryKey: Bool = true,
        configuration: VaultEncryptionConfiguration = .standard
    ) async throws -> Unlocked {
        guard !password.isEmpty else { throw VaultEncryptionError.emptyPassword }
        // Checked before the key is made, so that a store that is not empty costs nothing.
        try await requireEmptyPlain(adapter)
        let vault = try makeVault(
            password: password, withRecoveryKey: withRecoveryKey, configuration: configuration)
        return try await create(on: adapter, vault: vault, configuration: configuration)
    }

    /// Writes the header of a vault made with ``makeVault(password:withRecoveryKey:configuration:)`` to the (empty)
    /// remote store, so that the user can be shown the recovery key and confirm it before anything is written (the
    /// conversion of an existing vault, ADR 0007).
    public static func create(
        on adapter: any SyncAdapter, vault: NewVault, configuration: VaultEncryptionConfiguration = .standard
    ) async throws -> Unlocked {
        try await requireEmptyPlain(adapter)
        do {
            _ = try await adapter.write(VaultHeader.fileName, data: try vault.header.encoded(), condition: .createOnly)
        } catch SyncAdapterError.preconditionFailed {
            throw VaultEncryptionError.alreadyEncrypted
        }
        let opened = try EncryptedSyncAdapter(
            inner: adapter, key: vault.key, header: vault.header, random: configuration.random)
        return Unlocked(adapter: opened, key: vault.key, recoveryKey: vault.recoveryKey)
    }

    private static func requireEmptyPlain(_ adapter: any SyncAdapter) async throws {
        switch try await inspect(adapter) {
        case .encrypted: throw VaultEncryptionError.alreadyEncrypted
        case .plain(let isEmpty): guard isEmpty else { throw VaultEncryptionError.remoteNotEmpty }
        }
    }

    public static func unlock(
        _ adapter: any SyncAdapter, password: String, configuration: VaultEncryptionConfiguration = .standard
    ) async throws -> Unlocked {
        let (header, _) = try await existingHeader(adapter)
        let key = try header.unlock(password: password, policy: configuration.policy)
        return Unlocked(
            adapter: try EncryptedSyncAdapter(inner: adapter, key: key, header: header, random: configuration.random),
            key: key, recoveryKey: nil)
    }

    public static func unlock(
        _ adapter: any SyncAdapter, recoveryKey: RecoveryKey,
        configuration: VaultEncryptionConfiguration = .standard
    ) async throws -> Unlocked {
        let (header, _) = try await existingHeader(adapter)
        let key = try header.unlock(recoveryKey: recoveryKey)
        return Unlocked(
            adapter: try EncryptedSyncAdapter(inner: adapter, key: key, header: header, random: configuration.random),
            key: key, recoveryKey: nil)
    }

    /// Opens the vault with the key a device kept (no password). The key must belong to the header.
    public static func unlock(
        _ adapter: any SyncAdapter, key: VaultKey, configuration: VaultEncryptionConfiguration = .standard
    ) async throws -> EncryptedSyncAdapter {
        let (header, _) = try await existingHeader(adapter)
        guard header.matches(key) else { throw VaultEncryptionError.keyDoesNotMatch }
        return try EncryptedSyncAdapter(inner: adapter, key: key, header: header, random: configuration.random)
    }

    /// Changes the password: only the wrapped key in the header is replaced (new salt, new nonce), the data on the
    /// server is untouched and other devices that hold the key keep working. The old password is checked first.
    public static func changePassword(
        on adapter: any SyncAdapter, from oldPassword: String, to newPassword: String,
        configuration: VaultEncryptionConfiguration = .standard
    ) async throws {
        let (header, version) = try await existingHeader(adapter)
        let key = try header.unlock(password: oldPassword, policy: configuration.policy)
        try await rewrite(
            header, version: version, on: adapter, key: key, newPassword: newPassword, configuration: configuration)
    }

    /// The password is forgotten: the recovery key opens the vault and a new password is set.
    public static func resetPassword(
        on adapter: any SyncAdapter, recoveryKey: RecoveryKey, to newPassword: String,
        configuration: VaultEncryptionConfiguration = .standard
    ) async throws {
        let (header, version) = try await existingHeader(adapter)
        let key = try header.unlock(recoveryKey: recoveryKey)
        try await rewrite(
            header, version: version, on: adapter, key: key, newPassword: newPassword, configuration: configuration)
    }

    /// Sets up (or replaces) the recovery key of an opened vault. The key is the proof of access.
    public static func setRecoveryKey(
        on adapter: any SyncAdapter, key: VaultKey, configuration: VaultEncryptionConfiguration = .standard
    ) async throws -> RecoveryKey {
        let (existing, version) = try await existingHeader(adapter)
        var header = existing
        guard header.matches(key) else { throw VaultEncryptionError.keyDoesNotMatch }
        let recovery = try RecoveryKey.generate(random: configuration.random)
        try header.setRecovery(recovery, for: key, nonce: try bytes(configuration.random, 12))
        try await write(header, version: version, on: adapter)
        return recovery
    }

    /// Takes the recovery key away from an opened vault without a new one: the header no longer holds the key wrapped
    /// by it, so the old words open nothing. The password stays the only way in. A header that has no recovery key
    /// is left as it is. The key is the proof of access. Copies of the old header (a backup of the server, a server
    /// that kept a version) still hold the old wrap.
    public static func removeRecoveryKey(
        on adapter: any SyncAdapter, key: VaultKey
    ) async throws {
        let (existing, version) = try await existingHeader(adapter)
        guard existing.matches(key) else { throw VaultEncryptionError.keyDoesNotMatch }
        guard existing.recoveryWrap != nil else { return }
        var header = existing
        header.removeRecovery()
        try await write(header, version: version, on: adapter)
    }

    // MARK: Internals

    // swiftlint:disable:next function_parameter_count
    private static func rewrite(
        _ header: VaultHeader, version: String, on adapter: any SyncAdapter, key: VaultKey, newPassword: String,
        configuration: VaultEncryptionConfiguration
    ) async throws {
        guard !newPassword.isEmpty else { throw VaultEncryptionError.emptyPassword }
        var updated = header
        let kdf = configuration.passwordKDF(salt: try bytes(configuration.random, 16))
        try updated.setPassword(
            newPassword, for: key, nonce: try bytes(configuration.random, 12), kdf: kdf, policy: configuration.policy)
        try await write(updated, version: version, on: adapter)
    }

    private static func write(_ header: VaultHeader, version: String, on adapter: any SyncAdapter) async throws {
        if !adapter.capabilities.contains(.conditionalWrite) {
            // The store ignores the condition: look at the header right before the write (best effort, a short
            // window remains) and do not overwrite a newer one with a stale copy.
            let current = try await adapter.stat(VaultHeader.fileName)
            guard let current, RemoteVersion.same(current.version, version) else {
                throw VaultEncryptionError.headerChanged
            }
        }
        do {
            _ = try await adapter.write(
                VaultHeader.fileName, data: try header.encoded(), condition: .matches(version: version))
        } catch SyncAdapterError.preconditionFailed {
            throw VaultEncryptionError.headerChanged
        }
    }

    private static func existingHeader(_ adapter: any SyncAdapter) async throws -> (VaultHeader, String) {
        switch try await inspect(adapter) {
        case .encrypted(let header, let version): return (header, version)
        case .plain: throw VaultEncryptionError.remoteNotEncrypted
        }
    }

    private static func readHeaderFile(_ adapter: any SyncAdapter) async throws -> RemoteFile? {
        do { return try await adapter.read(VaultHeader.fileName) } catch SyncAdapterError.notFound { return nil }
    }

    private static func bytes(_ random: any LockRandom, _ count: Int) throws -> Data {
        let values = random.bytes(count)
        guard values.count == count else { throw VaultEncryptionError.randomSourceFailure }
        return Data(values)
    }
}
