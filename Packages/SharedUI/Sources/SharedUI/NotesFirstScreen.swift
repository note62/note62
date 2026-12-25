import IconKit
import VaultKit

// What the tree of the notes on iPhone and iPad shows (docs/09).

extension TreeItem {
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
