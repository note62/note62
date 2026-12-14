import Foundation
import VaultKit

// Opening and closing the folders of the tree.

extension VaultSession {
    public func isExpanded(_ path: String) -> Bool { expanded.contains(path) }

    public func setExpanded(_ path: String, _ value: Bool) {
        guard let item = root.item(at: path), item.isFolder, !path.isEmpty else { return }
        if value { expanded.insert(path) } else { expanded.remove(path) }
        rebuildRows()
        persistWorkspace()
    }

    /// Collapses every folder of the tree.
    public func collapseAll() {
        guard !expanded.isEmpty else { return }
        expanded = []
        rebuildRows()
        persistWorkspace()
    }

    public func toggle(_ path: String) {
        setExpanded(path, !expanded.contains(path))
    }

    /// Right arrow: expands the selected folder.
    public func expandSelection() {
        guard let selection, root.item(at: selection)?.isFolder == true else { return }
        setExpanded(selection, true)
    }

    /// Left arrow: collapses the selected folder, or moves the selection to its parent folder.
    public func collapseSelection() {
        guard let selection else { return }
        if expanded.contains(selection) {
            setExpanded(selection, false)
        } else {
            let parent = VaultPath.parent(of: selection)
            if !parent.isEmpty { self.selection = parent }
        }
    }
}
