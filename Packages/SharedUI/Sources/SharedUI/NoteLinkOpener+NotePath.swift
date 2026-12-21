import Foundation
import VaultKit

extension NoteLinkOpener {
    /// The window for a link whose vault ID no vault here has yet (#1026): a vault that has not taken the shared ID
    /// of its server yet still opens the note when it alone holds a note at the path of the link, open in a window
    /// or remembered. Otherwise the alert says the vault is not known yet; it names no vault, because the link
    /// may mean none of them (an older link with a name gets the alert that names it).
    func windowHoldingNote(of link: NoteLink, source: AppModel) async -> Result<AppModel?, NoteLinkFailure> {
        // Every remembered vault, open ones too: a window may swap its vault while this runs.
        let others = source.recents.filter { !source.trashedRecents.contains($0.id) }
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
        await pathLookupDidFinish?()
        // The windows are looked at after the lookup: meanwhile one may have opened another vault (or one of those
        // found on disk), so what they hold now is what counts.
        let now = windows.compactMap(\.model)
        var open: [UUID: AppModel] = [:]
        for model in now {
            guard let session = model.session, session.root.item(at: path)?.opensInEditor == true else { continue }
            // Two windows with the vault: the one the user works in, as the lookup by ID and by name does.
            if open[session.vault.id] == nil || model === lastActive { open[session.vault.id] = model }
        }
        let found = Set(open.keys).union(held.map(\.id))
        guard found.count == 1, let id = found.first else {
            // An older link names its vault too (#1008): the alert that names it.
            return .failure(link.vault.map { .unknownVault($0) } ?? .vaultNotKnownYet)
        }
        if let model = open[id] { return .success(model) }
        guard let recent = held.first(where: { $0.id == id }), !now.isEmpty else {
            return .failure(.vaultNotKnownYet)
        }
        return await window(opening: recent, live: now)
    }

    /// Whether the vault in `folder` has a file at `path` that its tree shows and the editor opens: not hidden, not an
    /// attachment the editor does not open, not excluded by its ignore rules (also through a folder), no symbolic link
    /// on the way, not in `.note62/` (the app checks the note again in the tree once the vault is open). Only a folder
    /// with its manifest counts, so nothing is created there.
    nonisolated static func holdsNote(at path: String, in folder: URL) -> Bool {
        guard let name = VaultPath.components(path).last, TreeItem.opensInEditor(fileNamed: name) else { return false }
        let manifest = folder.appendingPathComponent(Vault.metadataFolderName, isDirectory: true)
            .appendingPathComponent("vault.json")
        guard FileManager.default.fileExists(atPath: manifest.path), let vault = try? Vault.open(at: folder),
            !vault.isExcluded(path, isDirectory: false), let url = try? vault.url(for: path),
            let values = try? url.resourceValues(forKeys: [.isSymbolicLinkKey, .isRegularFileKey]),
            values.isSymbolicLink != true, values.isRegularFile == true
        else { return false }
        return spelledAsOnDisk(path, in: vault.rootURL)
    }

    /// Whether every component of `path` is spelled the way the folder lists it (NFC, letter case counts), as the tree
    /// matches it: a case-insensitive volume finds `a.md` for `A.md`, which the tree would not open.
    nonisolated static func spelledAsOnDisk(_ path: String, in root: URL) -> Bool {
        var folder = root
        for part in VaultPath.components(path) {
            let wanted = part.precomposedStringWithCanonicalMapping
            guard let names = try? FileManager.default.contentsOfDirectory(atPath: folder.path),
                names.contains(where: { $0.precomposedStringWithCanonicalMapping == wanted })
            else { return false }
            folder.appendPathComponent(part)
        }
        return true
    }
}
