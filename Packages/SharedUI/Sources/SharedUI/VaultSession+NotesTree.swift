import Foundation
import VaultKit

// The tree of the first screen of Notes on the iPhone (and later the column of the iPad). Its rows are
// ``VaultSession/rows``, the tree of the Mac; these are the rules that the touch screen adds (docs/09).

extension TreeItem {
    /// The number a row of a folder shows: the files directly in it, as the tree lists them.
    public var documentCount: Int {
        children.lazy.filter { !$0.isFolder }.count
    }
}

extension VaultSession {
    /// Expands `folder` and the folders above it, so that the tree shows what is in it. Nothing is selected.
    public func expandFolders(through folder: String) {
        guard !folder.isEmpty, root.item(at: folder)?.isFolder == true else { return }
        var missing: [String] = []
        var path = folder
        while !path.isEmpty {
            if !expanded.contains(path) { missing.append(path) }
            path = VaultPath.parent(of: path)
        }
        guard !missing.isEmpty else { return }
        expanded.formUnion(missing)
        rebuildRows()
        persistWorkspace()
    }

    /// Where New Note of the tree makes its note: the folder of the marked note (the one opened last), otherwise the
    /// top level of the vault.
    public var treeNewNoteFolder: String {
        guard let path = openNotePath, root.item(at: path) != nil else { return "" }
        return VaultPath.parent(of: path)
    }

    /// When Notes comes on screen: the folder of the marked note is open, so that it is seen where New Note puts its
    /// note, also when the note was opened from another place (Today, Home, Tasks).
    public func expandFolderOfMarkedNote() {
        expandFolders(through: treeNewNoteFolder)
    }

    /// What the selection of the tree works on: the picked items that still exist, in the order of the rows on screen;
    /// the ones in folders that are collapsed follow.
    public func pickedInTree(_ picked: Set<String>) -> [String] {
        TreeSelection.topLevel(picked.filter { root.item(at: $0) != nil }, ordered: rows.map(\.id))
    }
}
