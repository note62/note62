import Foundation
import VaultKit

extension NoteLinkOpener {
    /// The window for a link whose vault ID no vault here has yet (#1026): a vault that has not taken the shared ID
    /// of its server yet still opens the note when it alone holds a note at the path of the link, open in a window
    /// or remembered. Otherwise the alert says the vault is not known yet; it names no vault, because the link
    /// may mean none of them (an older link with a name gets the alert that names it).
    func windowHoldingNote(
        of link: NoteLink, live: [AppModel], source: AppModel
    ) async -> Result<AppModel?, NoteLinkFailure> {
        var open: [UUID: AppModel] = [:]
        for model in live {
            guard let session = model.session, open[session.vault.id] == nil,
                session.root.item(at: link.path)?.opensInEditor == true
            else { continue }
            open[session.vault.id] = model
        }
        let openIDs = Set(live.compactMap { $0.session?.vault.id })
        let others = source.recents.filter { !openIDs.contains($0.id) && !source.trashedRecents.contains($0.id) }
        let bookmarks = source.bookmarks
        let trash = source.trash
        let path = link.path
        let held = await OffMain.job {
            others.filter { recent in
                guard let folder = try? bookmarks.resolve(recent.bookmark).url, !trash.contains(folder) else {
                    return false
                }
                let scope = SecurityScope(url: folder)
                return Self.holdsNote(at: path, in: scope.url)
            }
        }.value
        guard open.count + Set(held.map(\.id)).count == 1 else {
            // An older link names its vault too (#1008): the alert that names it.
            return .failure(link.vault.map { .unknownVault($0) } ?? .vaultNotKnownYet)
        }
        if let model = open.values.first { return .success(model) }
        return await window(opening: held[0], live: live)
    }

    /// Whether `folder` has a regular file at `path` that no symbolic link leads to and that is not hidden (the app
    /// checks the note again in the tree of the vault once it is open).
    nonisolated static func holdsNote(at path: String, in folder: URL) -> Bool {
        var url = folder
        let parts = path.split(separator: "/").map(String.init)
        for (index, part) in parts.enumerated() {
            guard !part.hasPrefix(".") else { return false }
            url.appendPathComponent(part, isDirectory: index < parts.count - 1)
            guard let values = try? url.resourceValues(forKeys: [.isSymbolicLinkKey, .isRegularFileKey]),
                values.isSymbolicLink != true
            else { return false }
            if index == parts.count - 1 { return values.isRegularFile == true }
        }
        return false
    }
}
