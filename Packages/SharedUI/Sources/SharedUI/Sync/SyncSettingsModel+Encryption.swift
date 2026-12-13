import Foundation
import LockKit
import SyncKit

/// Where the set-up of the encryption of the server is.
public enum EncryptionStep: Equatable, Sendable {
    case idle
    /// The server holds an encrypted vault and this device has no key for it: the password is needed.
    case needsPassword
    /// The vault was just set up (or the key renewed): the recovery key is shown once, until the user confirms they
    /// saved it.
    case recoveryKey(RecoveryKey)
}

extension SyncSettingsModel {
    /// What turning the synchronization on needs when the server may be (or become) encrypted: the account is saved
    /// first (the synchronization still off), then the server is looked at, then the password is used to set up or to
    /// open the vault, and only then the synchronization is switched on. A wrong password, a server that is not empty
    /// and the like stop here with ``setupError``, and nothing is written to the server.
    func enableSynchronization() async {
        await apply(enable: false)
        guard setupError == nil, !hasChanges, service.account.isTested else { return }
        let remote: RemoteEncryptionState
        do { remote = try await service.inspectRemote() } catch {
            fail(error)
            return
        }
        let wantsEncryption = encryptServer || service.account.isEncrypted
        do {
            switch remote {
            case .encrypted:
                if !(try await service.hasUsableKey()) {
                    guard !encryptionPassword.isEmpty else {
                        encryptionStep = .needsPassword
                        return
                    }
                    try await service.unlockEncryption(password: encryptionPassword)
                }
                try await finishEnabling()
            case .empty where wantsEncryption:
                try validateNewPassword()
                guard understandsPasswordLoss else { throw SyncSetupError.encryption(.lossNotAcknowledged) }
                let recovery = try await service.enableEncryption(password: encryptionPassword)
                enablesAfterRecoveryKey = true
                clearTypedPasswords()
                encryptionStep = .recoveryKey(recovery)
            case .empty:
                try await finishEnabling()
            case .plainWithFiles where wantsEncryption:
                throw SyncSetupError.encryption(.serverNotEmpty)
            case .plainWithFiles:
                try await finishEnabling()
            }
        } catch {
            fail(error)
        }
    }

    /// The user wrote the recovery key down: the vault is ready. A key that was set up with the vault turns the
    /// synchronization on now; a renewed one only closes the dialog.
    public func confirmRecoveryKeySaved() async {
        guard case .recoveryKey = encryptionStep else { return }
        encryptionStep = .idle
        let enable = enablesAfterRecoveryKey
        enablesAfterRecoveryKey = false
        if enable { await perform { try await self.service.setEnabled(true) } }
        encryptServer = service.account.isEncrypted
    }

    /// Opens the encrypted server with the password typed (the synchronization failed with ``SyncFailure/Kind/passwordRequired``
    /// or the user is turning it on). A wrong password changes nothing.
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
            if service.isEnabled { await service.syncNow() }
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

    /// Creates a new recovery key (the old one stops working) and shows it.
    public func renewRecoveryKey() async {
        setupError = nil
        do {
            let recovery = try await service.renewRecoveryKey()
            enablesAfterRecoveryKey = false
            encryptionStep = .recoveryKey(recovery)
        } catch {
            fail(error)
        }
    }

    // MARK: Internals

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

    private func fail(_ error: any Error) {
        setupError = (error as? SyncSetupError) ?? .keychain((error as NSError).localizedDescription)
    }
}
