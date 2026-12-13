import Foundation

/// The switch "share the key through iCloud Keychain" of Settings › Synchronization › Encryption. The logic is in
/// `SyncService` (`setKeyShared(_:)`); this keeps the state for the view and turns a refusal into ``setupError``.
extension SyncSettingsModel {
    /// Reads the state of the sharing (the form opens, the account changed). A server that cannot be asked leaves
    /// it ``KeySharingState/unknown``: the switch waits instead of showing a guess.
    public func refreshKeySharing() async {
        guard service.canShareKey else {
            keySharing = .unavailable
            return
        }
        if case .changing = keySharing { return }
        do {
            keySharing = try await service.isKeyShared() ? .on : .off
        } catch {
            keySharing = .unknown
        }
    }

    /// Turns the sharing on or off. A refusal (the Keychain, the server, an unconfirmed recovery key) leaves the state
    /// as it was and is shown as ``setupError``.
    public func setKeySharing(_ on: Bool) async {
        if keySharing == .unknown || keySharing == .unavailable { await refreshKeySharing() }
        guard keySharing == .on || keySharing == .off else { return }
        let previous = keySharing
        setupError = nil
        keySharing = .changing(to: on)
        do {
            try await service.setKeyShared(on)
            keySharing = on ? .on : .off
        } catch {
            keySharing = previous
            setupError = (error as? SyncSetupError) ?? .keychain((error as NSError).localizedDescription)
            askAboutRecoveryKeyIfNeeded()
        }
    }
}
