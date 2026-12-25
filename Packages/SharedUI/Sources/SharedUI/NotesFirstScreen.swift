import IconKit
import VaultKit

// What the lists and the tree of the notes on iPhone and iPad show (docs/09). The iPad has a row "Notes Outside
// Folders" for the notes that lie in no folder; the tree of the iPhone shows them below the folders.

extension TreeItem {
    /// The notes of this folder in the order of a list: the pinned notes first, the rest as the tree has them. What the
    /// editor does not open is left out.
    public func listedDocuments(order: TreeSortOrder, pinned: [String]) -> [TreeItem] {
        let files = order.apply(to: childDocuments)
        let pins = Set(pinned)
        return files.filter { pins.contains($0.id) } + files.filter { !pins.contains($0.id) }
    }

    /// The icon of the tree.
    public var treeIcon: AppIcon {
        switch kind {
        case .folder: isAttachmentsFolder ? .attachment : .folder
        case .note: noteIcon
        case .attachment:
            switch attachmentKind {
            case .image: .photo
            case .pdf, .other: favoriteIcon
            }
        }
    }
}

/// Whether the tablet shows the row "Notes Outside Folders": when it has something, when it is the chosen list, and
/// while something is dragged, so that it can be dropped there.
public enum OutsideFoldersRow {
    public static func isShown(count: Int, isSelected: Bool, isDragging: Bool) -> Bool {
        count > 0 || isSelected || isDragging
    }
}
