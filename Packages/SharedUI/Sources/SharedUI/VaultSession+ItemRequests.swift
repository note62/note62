import Foundation
import VaultKit

// What a window asks before it moves an item to the trash, and which change ⌘Z takes back (docs/09).

/// What to do when the user asks to move the item at a path to the trash.
public enum TrashRequest: Equatable, Sendable {
    /// It cannot be moved from here (a locked note, a folder that holds one), or it is gone: tell the user why.
    case refused(ItemError)
    /// A folder takes its notes along: ask first (`notes` counts them, at any depth; `attachments` counts the other
    /// files).
    case confirmFolder(name: String, notes: Int, attachments: Int)
    /// A note: move it, the way back is offered afterwards.
    case go
}

/// The change that ⌘Z takes back now. There is one at a time: a move to the trash and a rename or a move replace each
/// other.
public enum LatestUndo: Equatable, Sendable {
    case trash
    case refactor
}

extension VaultSession {
    /// Decides how the move of `path` to the trash goes on, before anything is asked or moved.
    public func trashRequest(for path: String) -> TrashRequest {
        guard let item = root.item(at: path), !path.isEmpty else { return .refused(.notFound(path)) }
        do { try refuseLocked(path) } catch { return .refused((error as? ItemError) ?? .lockedNote) }
        guard item.isFolder else { return .go }
        return .confirmFolder(
            name: item.displayName, notes: noteCount(in: path), attachments: attachmentCount(in: path))
    }

    /// The change that can be taken back and was made last; `nil` when there is none.
    public var latestUndo: LatestUndo? {
        if items.lastTrashed != nil { return .trash }
        return lastRefactor != nil ? .refactor : nil
    }
}
