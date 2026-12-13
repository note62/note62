import Foundation
import VaultKit

// Archive (docs/09): a note or a folder moves into the folder that has the role Archive (docs/01), through the same
// plan as any move (the links are fixed, the way back is the one of a move). It goes straight into the root of that
// folder; the structure it had is not kept.

/// Why the archive action cannot run now.
public enum ArchiveBlock: Equatable, Sendable {
    /// No folder has the role Archive (or the vault does not use it, or the folder is gone).
    case noFolder
    /// Locked notes are not moved from here.
    case locked
    /// The note is being locked or moved to the trash, in this window or another one.
    case busy(ItemError)
}

/// What the archive action does for an item.
public enum ArchiveOffer: Equatable, Sendable {
    /// Not offered: the item is already in the archive, is the archive, holds it, or is not a note or a folder.
    case hidden
    case unavailable(ArchiveBlock)
    /// Moves the item into `folder`.
    case available(folder: String)
}

extension VaultSession {
    /// The folder with the role Archive, when there is one in the tree.
    public var archiveFolder: String? {
        guard let path = vault.folderRoles[.archive], !path.isEmpty, root.item(at: path)?.isFolder == true else {
            return nil
        }
        return path
    }

    /// What the archive action does for the item at `path`.
    public func archiveOffer(for path: String) -> ArchiveOffer {
        guard let item = root.item(at: path), !path.isEmpty, item.kind != .attachment else { return .hidden }
        guard let archive = archiveFolder else { return .unavailable(.noFolder) }
        if VaultPath.isDescendant(path, of: archive) || VaultPath.isDescendant(archive, of: path) { return .hidden }
        if item.isLocked { return .unavailable(.locked) }
        if let busy = busyError(for: path) { return .unavailable(.busy(busy)) }
        return .available(folder: archive)
    }

    /// The move of the item into the archive, ready to run (the plan is made when the view shows it, the preview
    /// appears when other notes change); `nil` unless the action is available.
    public func archiveModel(for path: String) -> RefactorModel? {
        guard case .available(let folder) = archiveOffer(for: path) else { return nil }
        return moveModel(for: path, into: folder)
    }
}
