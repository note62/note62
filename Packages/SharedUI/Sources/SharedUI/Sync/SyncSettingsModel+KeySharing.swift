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
        // What was read for another connection is not shown for this one; an answer that arrives after the
        // connection changed again is dropped (the view asks again for the new one).
        let connection = service.account
        keySharing = .unknown
        let state: KeySharingState
        do {
            state = try await service.isKeyShared() ? .on : .off
        } catch {
            state = .unknown
        }
        guard service.account == connection else { return }
        if case .changing = keySharing { return }
        keySharing = state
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
