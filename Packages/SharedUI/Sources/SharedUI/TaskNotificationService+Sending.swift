import Foundation

/// The changes of buttons that wait for the synchronization.
extension TaskNotificationService {
    // MARK: Changes to send

    private static let unsentKey = "taskNotifications.unsentVaults"

    /// The vaults with a change of a button that has not reached the synchronization. Kept across launches: the time of
    /// the app may end in the middle of sending.
    public var unsentVaults: Set<UUID> {
        Set((defaults.stringArray(forKey: Self.unsentKey) ?? []).compactMap(UUID.init(uuidString:)))
    }

    /// Sends the changes of the vault of `session`; it is in ``unsentVaults`` until that succeeded.
    public func send(_ session: VaultSession) async {
        let vaultID = session.vault.id
        let number = markUnsent(vaultID)
        // A newer change may have come meanwhile: only the latest mark is cleared by its send.
        if await sendChanges(session), sendNumbers[vaultID] == number { setUnsent(vaultID, false) }
    }

    /// The run of a background refresh. A change that waits stays in ``unsentVaults`` unless it is known to be on the
    /// server: a run that did not happen or left files out reports no failure either.
    public func synchronize(_ session: VaultSession) async {
        if unsentVaults.contains(session.vault.id) {
            await send(session)
        } else {
            await session.sync?.syncNow()
        }
    }

    /// Returns the number of this mark of the vault.
    @discardableResult
    func markUnsent(_ vaultID: UUID) -> Int {
        setUnsent(vaultID, true)
        let number = sendNumbers[vaultID, default: 0] + 1
        sendNumbers[vaultID] = number
        return number
    }

    /// The vault was sent some other way, or it is not remembered any more.
    public func forgetUnsent(_ vaultID: UUID) { setUnsent(vaultID, false) }

    private func setUnsent(_ vaultID: UUID, _ unsent: Bool) {
        var vaults = unsentVaults
        if unsent { vaults.insert(vaultID) } else { vaults.remove(vaultID) }
        defaults.set(vaults.map(\.uuidString).sorted(), forKey: Self.unsentKey)
    }
}
