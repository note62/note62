import VaultKit

extension VaultSession {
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
