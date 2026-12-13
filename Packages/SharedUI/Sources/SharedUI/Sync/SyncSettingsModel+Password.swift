import Foundation

extension SyncSettingsModel {
    /// The password typed in the prompt of an encrypted server ("Unlock"). While the synchronization is still being
    /// turned on (the form waits for the password of the vault), the password goes on with turning it on; otherwise
    /// (a running synchronization that needs the password, or another step of the set-up) it only opens the vault.
    public func submitPassword() async {
        if service.isEnabled || encryptionStep != .needsPassword {
            await unlock()
        } else {
            await setEnabled(true)
        }
    }
}
