import Foundation
import VaultKit

// The folder-first view of the tree that the phone and the tablet use (docs/09): a column of folders and a column
// with the notes of the chosen folder.

extension TreeItem {
    /// The folders below this item as flat rows (depth first), with the children of the folders in `expanded`
    /// shown. Notes and attachments are left out. The folder of attachments is hidden unless asked for, like in the
    /// sidebar.
    public func folderRows(expanded: Set<String>, showsAttachmentFolders: Bool = false) -> [TreeRow] {
        let hidden = { (item: TreeItem) in
            item.isHiddenFolder
                || (!showsAttachmentFolders && VaultPath.folded(item.name) == AttachmentNaming.folderName)
        }
        var result: [TreeRow] = []
        func append(_ items: [TreeItem], depth: Int) {
            for item in items where item.isFolder && !hidden(item) {
                let isExpanded = expanded.contains(item.id)
                let expandable = item.children.contains { $0.isFolder && !hidden($0) }
                result.append(TreeRow(item: item, depth: depth, isExpanded: isExpanded, isExpandable: expandable))
                if isExpanded { append(item.children, depth: depth + 1) }
            }
        }
        append(children, depth: 0)
        return result
    }

    /// What the list of this folder shows: the notes and the files the editor opens (diagrams, CSV, JSON, YAML)
    /// directly in it, in the order of the tree. Other attachments and the content of subfolders are left out.
    public var childDocuments: [TreeItem] {
        children.filter(\.opensInEditor)
    }
}
