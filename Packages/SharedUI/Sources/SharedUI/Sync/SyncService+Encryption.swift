import Foundation
import LockKit
import SyncKit

/// The encryption of the vault on the server (`docs/adr/0007-sifrovani-vaultu.md`, `docs/06-sync.md`): setting it up on
/// an empty server, joining an encrypted one with the password, changing the password, the recovery key. Every
/// operation works on the header of the vault through the raw adapter (`SyncBackend/makeAdapter(account:vault:)`),
/// never writes anything before the password is verified, and keeps the key only in the ``VaultKeyStore``.
extension SyncService {
    /// The data on the server are encrypted by this client.
    public var isEncrypted: Bool { account.isEncrypted }

    var keyAccount: String { AdapterPreparation.keyAccount(vault.id) }

    /// What the server of the saved account holds. A failure of the server is
    /// ``SyncEncryptionProblem/unreachable(_:)``.
    public func inspectRemote() async throws -> RemoteEncryptionState {
        try await mapped {
            switch try await VaultEncryption.inspect(try await rawAdapter()) {
            case .encrypted: .encrypted
            case .plain(let isEmpty): isEmpty ? .empty : .plainWithFiles
            }
        }
    }

    /// Whether this device has a key that opens the vault on the server of the saved account. A device without a key
    /// of its own takes the one iCloud Keychain shares, when it is there and fits (``setKeyShared(_:)``).
    public func hasUsableKey() async throws -> Bool {
        guard account.isEncrypted else { return try await adoptSharedKey() }
        let key: VaultKey?
        do { key = try await keys.loadKey(account: keyAccount) } catch { throw Self.keychain(error) }
        guard let key else { return try await adoptSharedKey() }
        do {
            _ = try await mapped {
                try await VaultEncryption.unlock(try await rawAdapter(), key: key, configuration: encryption)
            }
            return true
        } catch SyncSetupError.encryption(.passwordRequired) {
            return false
        }
    }

    /// Turns the empty server of the account into an encrypted vault and keeps its key on this device. The
    /// synchronization stays off: it is turned on after the user has seen the recovery key (the caller does that,
    /// ``setEnabled(_:)``). Returns the recovery key, to be shown once.
    ///
    /// A server that already holds files is refused (``SyncEncryptionProblem/serverNotEmpty``), a weak password too.
    public func enableEncryption(password: String) async throws -> RecoveryKey {
        guard SyncEncryptionPassword.isAcceptable(password) else {
            throw SyncSetupError.encryption(.weakPassword)
        }
        return try await exclusive {
            await quiesce()
            defer { resume() }
            // Before the header exists: a crash or a refusing Keychain after it must not leave a vault whose recovery
            // key nobody saw (the flag makes the next turning on renew and show the key).
            let wasPending = account.recoveryKeyPending
            try setRecoveryKeyPending(true)
            let created: VaultEncryption.Unlocked
            do {
                created = try await mapped {
                    try await VaultEncryption.create(
                        on: try await rawAdapter(), password: password, configuration: encryption)
                }
            } catch {
                // What proves that no header was written leaves the flag as it was. An unclear failure (the network
                // before or after the write) keeps it: a vault may exist whose key nobody saw, and the next opening
                // asks the user instead of deciding.
                if Self.provesNoHeaderWasWritten(error) { try? setRecoveryKeyPending(wasPending) }
                throw error
            }
            guard let recovery = created.recoveryKey else { throw SyncSetupError.encryption(.noRecoveryKey) }
            try await adopt(created.key, holdingSync: true)
            return recovery
        }
    }

    /// Opens the encrypted vault on the server with the password and keeps its key on this device. A wrong password
    /// changes nothing: no key is stored, nothing is written to the server.
    public func unlockEncryption(password: String) async throws {
        try await exclusive {
            await quiesce()
            defer { resume() }
            let unlocked = try await mapped {
                try await VaultEncryption.unlock(
                    try await rawAdapter(), password: password, configuration: encryption)
            }
            // A vault whose recovery key may never have been saved is opened with the synchronization held: it goes on
            // only after the user decided about the key.
            try await adopt(unlocked.key, holdingSync: account.recoveryKeyPending)
        }
    }

    /// Opens the encrypted vault with the recovery key (24 words) and keeps its key on this device. Unlike
    /// ``recoverEncryption(recoveryPhrase:newPassword:)`` nothing on the server changes.
    public func unlockEncryption(recoveryPhrase: String) async throws {
        let recoveryKey = try parse(recoveryPhrase)
        try await exclusive {
            await quiesce()
            defer { resume() }
            let unlocked = try await mapped {
                try await VaultEncryption.unlock(
                    try await rawAdapter(), recoveryKey: recoveryKey, configuration: encryption)
            }
            try await adopt(unlocked.key, holdingSync: account.recoveryKeyPending)
        }
    }

    /// The user has the recovery key of this vault saved (it was shown before, here or on another device): the
    /// synchronization may be turned on. Nothing on the server changes.
    public func confirmRecoveryKeySaved() async throws {
        try await exclusive { try setRecoveryKeyPending(false) }
    }

    /// Drops the flag of a set-up that never created a vault (the server turned out to be empty or plain).
    public func discardUnconfirmedRecoveryKey() async throws {
        try await exclusive { if !account.isEncrypted { try setRecoveryKeyPending(false) } }
    }

    /// Changes the password: only the wrapped key on the server is replaced, the data are untouched and the other
    /// devices keep working (they hold the key). The old password is checked first.
    public func changeEncryptionPassword(from old: String, to new: String) async throws {
        guard SyncEncryptionPassword.isAcceptable(new) else { throw SyncSetupError.encryption(.weakPassword) }
        try await exclusive {
            guard account.isEncrypted else { throw SyncSetupError.encryption(.serverNotEncrypted) }
            try await mapped {
                try await VaultEncryption.changePassword(
                    on: try await rawAdapter(), from: old, to: new, configuration: encryption)
            }
        }
    }

    /// The password is forgotten: the recovery key (24 words) opens the vault, a new password is set and the key is
    /// kept on this device.
    public func recoverEncryption(recoveryPhrase: String, newPassword: String) async throws {
        guard SyncEncryptionPassword.isAcceptable(newPassword) else { throw SyncSetupError.encryption(.weakPassword) }
        let recoveryKey = try parse(recoveryPhrase)
        try await exclusive {
            await quiesce()
            defer { resume() }
            let raw = try await rawAdapter()
            let unlocked = try await mapped {
                try await VaultEncryption.resetPassword(
                    on: raw, recoveryKey: recoveryKey, to: newPassword, configuration: encryption)
                return try await VaultEncryption.unlock(raw, recoveryKey: recoveryKey, configuration: encryption)
            }
            // The user holds a working recovery key: nothing is left to confirm.
            try setRecoveryKeyPending(false)
            try await adopt(unlocked.key, holdingSync: false)
        }
    }

    /// A new recovery key for the vault, which replaces the old one (the old one stops working). Needs the key of
    /// this device, so it works when the password is not at hand. Returns the key, to be shown once.
    public func renewRecoveryKey() async throws -> RecoveryKey {
        try await exclusive {
            guard account.isEncrypted else { throw SyncSetupError.encryption(.serverNotEncrypted) }
            let key: VaultKey?
            do { key = try await keys.loadKey(account: keyAccount) } catch { throw Self.keychain(error) }
            guard let key else { throw SyncSetupError.encryption(.passwordRequired) }
            try setRecoveryKeyPending(true)
            return try await mapped {
                try await VaultEncryption.setRecoveryKey(
                    on: try await rawAdapter(), key: key, configuration: encryption)
            }
        }
    }

    // MARK: Internals

    /// Errors that show the header of the vault was not written: another vault is already there, the server is not
    /// empty, the password or the account was refused before anything was sent.
    private static func provesNoHeaderWasWritten(_ error: any Error) -> Bool {
        switch error {
        case SyncSetupError.encryption(.passwordRequired), SyncSetupError.encryption(.serverNotEmpty),
            SyncSetupError.encryption(.weakPassword), SyncSetupError.missingCredentials, SyncSetupError.notTested:
            true
        default: false
        }
    }

    func setRecoveryKeyPending(_ pending: Bool) throws {
        guard account.recoveryKeyPending != pending else { return }
        var updated = account
        updated.recoveryKeyPending = pending
        try accounts.save(updated, vault: vault.id)
        account = updated
    }

    /// Keeps `key` on this device and marks the account as encrypted; a stale failure is gone. With `holdingSync` the
    /// synchronization is switched off until the caller turns it on (after the user has saved the recovery key).
    func adopt(_ key: VaultKey, holdingSync: Bool) async throws {
        do { try await keys.saveKey(key, account: keyAccount) } catch { throw Self.keychain(error) }
        var updated = account
        updated.isEncrypted = true
        if holdingSync { updated.isEnabled = false }
        try accounts.save(updated, vault: vault.id)
        account = updated
        clearState()
    }

    func rawAdapter() async throws -> any SyncAdapter {
        guard account.isTested else { throw SyncSetupError.notTested }
        return try await backend.makeAdapter(account: account, vault: vault)
    }

    private func parse(_ phrase: String) throws -> RecoveryKey {
        do { return try RecoveryKey(phrase: phrase) } catch {
            throw SyncSetupError.encryption(.invalidRecoveryKey)
        }
    }

    /// Runs `work` and turns what the encryption layer or the server says into ``SyncSetupError`` (no secret is in
    /// any of them).
    func mapped<T>(_ work: () async throws -> T) async throws -> T {
        do {
            return try await work()
        } catch let error as VaultEncryptionError {
            throw SyncSetupError.encryption(SyncEncryptionProblem(error))
        } catch SyncAdapterError.unauthorized {
            // The server refused the login of the account: that is not a problem of the encryption.
            throw SyncSetupError.missingCredentials
        } catch let error as SyncAdapterError {
            let failure = SyncFailure(error)
            throw SyncSetupError.encryption(
                .unreachable(failure.detail.isEmpty ? String(describing: failure.kind) : failure.detail))
        }
    }
}
