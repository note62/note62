import IconKit
import SwiftUI
import VaultKit

// The first screen of the Notes tab of the phone (docs/09): the folders of the vault and, below them, the documents
// that lie directly in it. The tablet has a row "Notes Outside Folders" for them instead.

/// A screen above the first one in the stack of the phone (compact width).
public enum PhoneNotesScreen: Hashable, Sendable {
    /// The notes of a folder, or the tags.
    case list
    case note
}

/// The stack of the Notes tab of the phone, derived from what the window shows. There is no list for the notes that
/// lie in no folder, so a note opened from the first screen goes back to it.
public enum PhoneNotesStack {
    /// `showsList` says whether there is a list between the first screen and the note.
    public static func path(for column: NavigationSplitViewColumn, showsList: Bool) -> [PhoneNotesScreen] {
        let list: [PhoneNotesScreen] = showsList ? [.list] : []
        if column == .content { return list }
        if column == .detail { return list + [.note] }
        return []
    }

    /// The column that stands for a stack the person went back to.
    public static func column(for path: [PhoneNotesScreen]) -> NavigationSplitViewColumn {
        switch path.last {
        case nil: .sidebar
        case .list: .content
        case .note: .detail
        }
    }
}

extension TreeItem {
    /// The files directly in this folder in the order of a list: the pinned notes first, the rest as the tree has
    /// them. The list of a folder leaves out what the editor does not open (`editedOnly`); the first screen of the
    /// phone shows every file the tree shows.
    public func listedDocuments(order: TreeSortOrder, pinned: [String], editedOnly: Bool) -> [TreeItem] {
        let files = order.apply(to: editedOnly ? childDocuments : children.filter { !$0.isFolder })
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
