import Foundation

extension SyncSettingsModel {
    /// Asks the server whether the vault has a recovery key (the settings show what can be done with it). A server
    /// that cannot be reached leaves it unknown.
    public func loadRecoveryKeyState() async {
        guard service.isEncrypted else {
            hasRecoveryKey = nil
            return
        }
        hasRecoveryKey = try? await service.hasRecoveryKey()
    }

    /// The user confirmed that the recovery key is to be taken away with no new one: only the password opens the vault
    /// from now on. Returns whether it was done; a failure is in ``setupError``.
    @discardableResult
    public func removeRecoveryKey() async -> Bool {
        setupError = nil
        do {
            try await service.removeRecoveryKey()
        } catch {
            fail(error)
            return false
        }
        hasRecoveryKey = false
        // Nothing is left to decide about a key that does not exist; a synchronization that waited for it goes on.
        if encryptionStep == .recoveryKeyUnconfirmed || enablesAfterRecoveryKey { await finishRecoveryDecision() }
        return true
    }
}
