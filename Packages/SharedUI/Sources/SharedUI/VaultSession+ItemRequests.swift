import Foundation
import VaultKit

// What a window asks before it moves an item to the trash, and which change ⌘Z takes back (docs/09).

/// What to do when the user asks to move the item at a path to the trash.
public enum TrashRequest: Equatable, Sendable {
    /// It cannot be moved from here (a locked note, a folder that holds one), or it is gone: tell the user why.
    case refused(ItemError)
    /// A folder takes its notes along: ask first (`notes` counts them, at any depth).
    case confirmFolder(name: String, notes: Int)
    /// A note: move it, the way back is offered afterwards.
    case go
}

/// The change that ⌘Z takes back now: the newer of the last move to the trash and the last rename or move.
public enum LatestUndo: Equatable, Sendable {
    case trash
    case refactor
}

extension VaultSession {
    /// Decides how the move of `path` to the trash goes on, before anything is asked or moved.
    public func trashRequest(for path: String) -> TrashRequest {
        guard let item = root.item(at: path), !path.isEmpty else { return .refused(.notFound(path)) }
        do { try refuseLocked(path) } catch { return .refused((error as? ItemError) ?? .lockedNote) }
        return item.isFolder ? .confirmFolder(name: item.displayName, notes: noteCount(in: path)) : .go
    }

    /// The change that can be taken back and was made last; `nil` when there is none.
    public var latestUndo: LatestUndo? {
        switch (items.lastTrashed != nil, lastRefactor != nil) {
        case (false, false): nil
        case (true, false): .trash
        case (false, true): .refactor
        case (true, true): items.trashStamp > items.refactorStamp ? .trash : .refactor
        }
    }
}
