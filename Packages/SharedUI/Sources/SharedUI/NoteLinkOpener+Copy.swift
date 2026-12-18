import Foundation
import VaultKit

// "Copy to…" of the card of a file from outside the vault (docs/09): the user picks a vault of the list of vaults and a
// folder of it.

extension NoteLinkOpener {
    /// The window that has the vault `id` open, the one of `session` first.
    public func openSession(forVault id: UUID, preferring session: VaultSession?) -> VaultSession? {
        if let session, session.vault.id == id { return session }
        return windows.compactMap(\.model).compactMap(\.session).first { $0.vault.id == id }
    }

    /// The vaults a copy can go into: the list of vaults (`VaultLibrary`), the vault of `session` among them.
    public func copyTargets(for session: VaultSession) -> [(id: UUID, name: String)] {
        let model = windows.compactMap(\.model).first { $0.session === session }
        model?.refreshRecents()
        var list = (model?.recents ?? []).map { (id: $0.id, name: $0.name) }
        if !list.contains(where: { $0.id == session.vault.id }) {
            list.insert((id: session.vault.id, name: session.vault.name), at: 0)
        }
        return list
    }

    /// Copies the file of `card` (shown in `source`) into `folder` of the vault `vaultID`. A vault that no window has
    /// open opens in a free window, else in the window of the user (as for a link); the copy opens there. Returns the
    /// failure, which is also left on the card for the alert.
    @discardableResult
    public func copyExternalFile(
        _ card: ExternalFileCard, from source: VaultSession, toVault vaultID: UUID, folder: String
    ) async -> ExternalFileFailure? {
        let failure = ExternalFileFailure.copyFailed(name: card.name)
        let target: VaultSession
        if let open = openSession(forVault: vaultID, preferring: source) {
            target = open
        } else {
            let live = windows.compactMap(\.model)
            guard let known = live.first(where: { $0.session?.vault.id == source.vault.id }) ?? live.first else {
                return fail(card, failure, source: source, on: nil)
            }
            known.refreshRecents()
            guard let recent = known.recents.first(where: { $0.id == vaultID }),
                let model = await openWindow(for: recent, from: live), let session = model.session,
                session.vault.id == vaultID
            else { return fail(card, failure, source: source, on: lastActive ?? live.first) }
            target = session
        }
        // A vault that was only opened now has no folder the user picked: the root, unless the folder is there.
        let place = target.root.item(at: folder)?.isFolder == true || folder.isEmpty ? folder : ""
        switch await target.copyExternalFile(card, intoFolder: place) {
        case .failure(let result):
            return fail(card, result, source: source, on: windows.compactMap(\.model).first { $0.session === target })
        case .success:
            // The card of this window is replaced by the copy; the one of another window is closed.
            if target !== source, source.externalFile === card { source.closeExternalFile() }
            return nil
        }
    }

    /// Shows the failure where the user looks: on the card while a window still shows it, else (the window of the source
    /// switched its vault to the target one) as the alert of the window .
    private func fail(
        _ card: ExternalFileCard, _ failure: ExternalFileFailure, source: VaultSession, on model: AppModel?
    ) -> ExternalFileFailure {
        if source.externalFile === card {
            card.copyFailure = failure
        } else {
            (model ?? lastActive ?? windows.compactMap(\.model).first)?.fileFailure = failure
        }
        return failure
    }
}
