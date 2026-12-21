import Foundation
import VaultKit

// Files that Finder opens (double click, "Open With", a drop on the icon in the Dock; docs/09): a file in a vault
// opens in the window of that vault, any other file in a read-only card of the window the user works in.

extension NoteLinkOpener {
    /// Opens one file. Returns the failure for tests; the window shows it as an alert.
    @discardableResult
    func openFile(_ url: URL) async -> ExternalFileFailure? {
        let file = url.standardizedFileURL
        let live = windows.compactMap(\.model)
        guard let source = lastActive ?? live.first else {
            ExternalOpenLog.error("not delivered: no window")
            return nil
        }
        // The window the user works in comes first, so a vault that is open in two windows answers there.
        let ordered = (lastActive.map { first in [first] + live.filter { $0 !== first } } ?? live)
        let open = ordered.compactMap { model in model.session.map { (model: model, session: $0) } }

        // 1. A file in a vault that a window has open.
        if let hit = ExternalFilePlacement.firstFolder(holding: file, among: open.map { $0.session.vault.rootURL }) {
            let (model, session) = open[hit.index]
            return await show(file, relativePath: hit.path, in: model, session: session)
        }
        // 2. A file in a remembered vault: its window opens.
        source.refreshRecents()
        let openIDs = Set(open.map { $0.session.vault.id })
        let remembered = source.recents.filter { !openIDs.contains($0.id) }
        let folders = remembered.map { source.rememberedFolder(of: $0) }
        let known = folders.enumerated().compactMap { index, folder in folder.map { (index, $0) } }
        if let hit = ExternalFilePlacement.firstFolder(holding: file, among: known.map(\.1)) {
            let recent = remembered[known[hit.index].0]
            guard let model = await openWindow(for: recent, from: live), let session = model.session else {
                ExternalOpenLog.error("not delivered: its vault did not open (the window shows why)")
                return nil
            }
            return await show(file, relativePath: hit.path, in: model, session: session)
        }
        // 3. A file outside every vault: a card in the vault the user works in, else in the one used last.
        if let target = open.first {
            return await card(for: file, in: target.model, session: target.session)
        }
        guard let last = source.recents.first else { return report(.noVault, on: source) }
        guard let model = await openWindow(for: last, from: live), let session = model.session else {
            ExternalOpenLog.error("not delivered: the vault used last did not open (the window shows why)")
            return nil
        }
        return await card(for: file, in: model, session: session)
    }

    /// A file below the vault: a note opens as after a click in the tree; what the tree does not open in the editor
    /// (hidden by an ignore rule, an image, a folder of the app) is shown in a card like a file from outside.
    private func show(
        _ file: URL, relativePath: String, in model: AppModel, session: VaultSession
    ) async -> ExternalFileFailure? {
        let path = ExternalFilePlacement.canonicalPath(relativePath, in: session.root)
        if let path, session.root.item(at: path)?.opensInEditor == true {
            ExternalOpenLog.notice("delivered to window \(ExternalOpenLog.id(model)): a note of its vault, opened")
            session.open(path)
            return nil
        }
        return await card(for: file, in: model, session: session)
    }

    private func card(for file: URL, in model: AppModel, session: VaultSession) async -> ExternalFileFailure? {
        ExternalOpenLog.notice(
            "delivered to window \(ExternalOpenLog.id(model)), session \(ExternalOpenLog.id(session)): a card")
        guard let failure = await session.showExternalFile(file) else { return nil }
        return report(failure, on: model)
    }

    /// A window without a vault takes the vault, else the window the user works in swaps its vault (as the menu does).
    func openWindow(for recent: RecentVault, from live: [AppModel]) async -> AppModel? {
        let model = live.first { $0.session == nil && !$0.isOpening } ?? lastActive ?? live.first
        guard let model else { return nil }
        await model.open(recent: recent)
        return model.session?.vault.id == recent.id ? model : nil
    }

    private func report(_ failure: ExternalFileFailure, on model: AppModel) -> ExternalFileFailure {
        ExternalOpenLog.error("not shown: \(failure.logReason), window \(ExternalOpenLog.id(model)) shows an alert")
        model.fileFailure = failure
        return failure
    }
}
