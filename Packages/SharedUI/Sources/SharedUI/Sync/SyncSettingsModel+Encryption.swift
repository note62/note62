import Foundation
import LockKit
import SyncKit

/// Where the set-up of the encryption of the server is.
public enum EncryptionStep: Equatable, Sendable {
    case idle
    /// The server holds an encrypted vault and this device has no key for it: the password is needed.
    case needsPassword
    /// The account is encrypted but there is no vault on the server (a new empty one): a new vault with a new
    /// password can be set up.
    case needsNewVault
    /// The vault was just set up (or the key renewed): the recovery key is shown once, until the user confirms they
    /// saved it.
    case recoveryKey(RecoveryKey)
    /// The vault on the server may have a recovery key nobody confirmed as saved here (a set-up that ended unclearly,
    /// or one made on another device). The user chooses: keep the key they have, or make a new one (the old one stops
    /// working). Nothing is replaced without that choice.
    case recoveryKeyUnconfirmed
}

extension SyncSettingsModel {
    /// What turning the synchronization on needs when the server may be (or become) encrypted. An account that is not
    /// encrypted and does not want to be is saved and switched on at once, as it always was; the server is looked at
    /// then, and an encrypted one asks for its password. An account that is or wants to be encrypted is saved with the
    /// synchronization off, the server is looked at, the password sets up or opens the vault, the recovery key is
    /// shown, and only then the synchronization goes on (a server that cannot be reached leaves it off: nothing is
    /// uploaded before the state of the server is known). A wrong password, a server that is not empty and the like
    /// stop with ``setupError``, and nothing is written to the server.
    func enableSynchronization() async {
        if encryptServer, !service.account.isEncrypted, service.isEnabled {
            setupError = .encryption(.turnOffFirst)
            return
        }
        // An earlier set-up that may have created a vault counts as wanting encryption until the server says otherwise.
        let account = service.account
        var wantsEncryption = encryptServer || account.isEncrypted || account.recoveryKeyPending
        await apply(enable: !wantsEncryption)
        guard setupError == nil, !hasChanges, service.account.isTested else { return }
        do {
            let remote = try await service.inspectRemote()
            if remote != .encrypted, !service.account.isEncrypted, service.account.recoveryKeyPending {
                // No vault is there: the set-up never created one, and the flag is a leftover.
                try await service.discardUnconfirmedRecoveryKey()
                wantsEncryption = encryptServer
            }
            switch remote {
            case .encrypted:
                try await openEncryptedServer()
            case .empty where wantsEncryption:
                try await setUpNewVault()
            case .plainWithFiles where wantsEncryption:
                throw SyncSetupError.encryption(.serverNotEmpty)
            case .empty, .plainWithFiles:
                try await finishEnabling()
            }
        } catch {
            fail(error)
        }
    }

    /// Sets up a new encrypted vault on the (empty) server of the account, for an encrypted account whose server has
    /// no vault (the address changed, the server was reset). The password and the confirmation are typed first.
    public func createVault() async {
        setupError = nil
        do {
            switch try await service.inspectRemote() {
            case .empty: try await setUpNewVault()
            case .plainWithFiles: throw SyncSetupError.encryption(.serverNotEmpty)
            case .encrypted: encryptionStep = .needsPassword
            }
        } catch {
            fail(error)
        }
    }

    /// The user wrote the recovery key down: the vault is ready. A key that was set up with the vault turns the
    /// synchronization on now; a renewed one only closes the dialog.
    public func confirmRecoveryKeySaved() async {
        guard case .recoveryKey = encryptionStep else { return }
        do {
            try await service.confirmRecoveryKeySaved()
        } catch {
            fail(error)
            return
        }
        await finishRecoveryDecision()
    }

    func finishRecoveryDecision() async {
        encryptionStep = .idle
        let enable = enablesAfterRecoveryKey
        enablesAfterRecoveryKey = false
        if enable { await perform { try await self.service.setEnabled(true) } }
        encryptServer = service.account.isEncrypted
    }

    /// Opens the encrypted server with the password typed (the synchronization failed with
    /// ``SyncFailure/Kind/passwordRequired`` or the user is turning it on). A wrong password changes nothing. A server
    /// that holds no vault any more asks for a new one (``EncryptionStep/needsNewVault``).
    public func unlock() async {
        setupError = nil
        guard !encryptionPassword.isEmpty else {
            setupError = .encryption(.wrongPassword)
            return
        }
        do {
            try await service.unlockEncryption(password: encryptionPassword)
            clearTypedPasswords()
            encryptionStep = .idle
            if service.account.recoveryKeyPending {
                // The service held the synchronization; it goes on after the user decided about the key.
                encryptionStep = .recoveryKeyUnconfirmed
                enablesAfterRecoveryKey = true
            } else if service.isEnabled {
                await service.syncNow()
            }
        } catch SyncSetupError.encryption(.serverNotEncrypted) {
            await offerNewVaultOnlyOnAnEmptyServer()
        } catch {
            fail(error)
        }
    }

    /// The server holds no vault any more. A new one can only be set up on an empty server; one that holds files
    /// (its encryption was turned off) is refused with the reason, and nothing is written to it.
    private func offerNewVaultOnlyOnAnEmptyServer() async {
        do {
            switch try await service.inspectRemote() {
            case .empty: encryptionStep = .needsNewVault
            case .plainWithFiles: setupError = .encryption(.serverNotEncrypted)
            case .encrypted: encryptionStep = .needsPassword
            }
        } catch {
            fail(error)
        }
    }

    public func changePassword(current: String, new: String, repeated: String) async -> Bool {
        setupError = nil
        do {
            guard new == repeated else { throw SyncSetupError.encryption(.passwordsDiffer) }
            try await service.changeEncryptionPassword(from: current, to: new)
            return true
        } catch {
            fail(error)
            return false
        }
    }

    /// The password is forgotten: the 24 words open the vault and a new password is set.
    public func recover(phrase: String, newPassword: String, repeated: String) async -> Bool {
        setupError = nil
        do {
            guard newPassword == repeated else { throw SyncSetupError.encryption(.passwordsDiffer) }
            try await service.recoverEncryption(recoveryPhrase: phrase, newPassword: newPassword)
            encryptionStep = .idle
            if service.isEnabled { await service.syncNow() }
            return true
        } catch {
            fail(error)
            return false
        }
    }

    /// Opens the question about an unconfirmed recovery key (the row in the settings, or a refused action).
    public func askAboutRecoveryKey() {
        guard service.account.recoveryKeyPending, service.account.isEncrypted else { return }
        encryptionStep = .recoveryKeyUnconfirmed
        // A synchronization that is off goes on after the decision; one that runs just keeps running.
        enablesAfterRecoveryKey = !service.isEnabled
    }

    /// The question was closed without an answer (or its action failed): the decision stays available.
    public func dismissRecoveryKeyQuestion() {
        if encryptionStep == .recoveryKeyUnconfirmed { encryptionStep = .idle }
    }

    /// The user has the recovery key of the vault saved: the synchronization goes on, nothing on the server changes.
    public func keepRecoveryKey() async {
        guard service.account.recoveryKeyPending else { return }
        setupError = nil
        do {
            try await service.confirmRecoveryKeySaved()
        } catch {
            fail(error)
            return
        }
        await finishRecoveryDecision()
    }

    /// The user has no saved key: a new one replaces the old (which stops working) and is shown.
    public func replaceUnconfirmedRecoveryKey() async {
        guard service.account.recoveryKeyPending else { return }
        setupError = nil
        do {
            try await showRenewedRecoveryKey(thenEnable: enablesAfterRecoveryKey)
        } catch {
            fail(error)
        }
    }

    /// Creates a new recovery key (the old one stops working) and shows it.
    public func renewRecoveryKey() async {
        setupError = nil
        do {
            try await showRenewedRecoveryKey(thenEnable: false)
        } catch {
            fail(error)
        }
    }

    // MARK: Internals

    /// The server holds an encrypted vault: open it with the key of this device or the password, show a recovery key
    /// nobody confirmed (a set-up that ended before the user saw it), and turn the synchronization on.
    private func openEncryptedServer() async throws {
        if !(try await service.hasUsableKey()) {
            guard !encryptionPassword.isEmpty else {
                encryptionStep = .needsPassword
                return
            }
            try await service.unlockEncryption(password: encryptionPassword)
        }
        if service.account.recoveryKeyPending {
            clearTypedPasswords()
            encryptionStep = .recoveryKeyUnconfirmed
            enablesAfterRecoveryKey = true
            return
        }
        try await finishEnabling()
    }

    private func setUpNewVault() async throws {
        if service.account.isEncrypted, encryptionPassword.isEmpty, encryptionPasswordRepeat.isEmpty {
            encryptionStep = .needsNewVault
            return
        }
        try validateNewPassword()
        guard understandsPasswordLoss else { throw SyncSetupError.encryption(.lossNotAcknowledged) }
        let recovery: RecoveryKey
        do {
            recovery = try await service.enableEncryption(password: encryptionPassword)
        } catch SyncSetupError.encryption(.passwordRequired) {
            // Another device set the vault up first: this one joins it with that vault's password.
            clearTypedPasswords()
            encryptServer = false
            encryptionStep = .needsPassword
            throw SyncSetupError.encryption(.passwordRequired)
        }
        enablesAfterRecoveryKey = true
        clearTypedPasswords()
        encryptionStep = .recoveryKey(recovery)
    }

    private func showRenewedRecoveryKey(thenEnable: Bool) async throws {
        let recovery = try await service.renewRecoveryKey()
        hasRecoveryKey = true
        enablesAfterRecoveryKey = thenEnable
        encryptionStep = .recoveryKey(recovery)
    }

    private func finishEnabling() async throws {
        clearTypedPasswords()
        encryptionStep = .idle
        try await service.setEnabled(true)
        encryptServer = service.account.isEncrypted
    }

    private func validateNewPassword() throws {
        guard SyncEncryptionPassword.isAcceptable(encryptionPassword) else {
            throw SyncSetupError.encryption(.weakPassword)
        }
        guard encryptionPassword == encryptionPasswordRepeat else { throw SyncSetupError.encryption(.passwordsDiffer) }
    }

    private func clearTypedPasswords() {
        encryptionPassword = ""
        encryptionPasswordRepeat = ""
        understandsPasswordLoss = false
    }

    func fail(_ error: any Error) {
        setupError = (error as? SyncSetupError) ?? .keychain((error as NSError).localizedDescription)
        askAboutRecoveryKeyIfNeeded()
    }

    /// An action was refused because the recovery key of the vault is unconfirmed (a window closed after a new key was
    /// made): the question comes up, so the refusal is not a dead end.
    func askAboutRecoveryKeyIfNeeded() {
        if setupError == .encryption(.recoveryKeyNotConfirmed), service.account.isEncrypted {
            askAboutRecoveryKey()
        }
    }
}
