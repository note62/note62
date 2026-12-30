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
    /// The folder has a role, or a folder below it has: the roles stay where they are.
    case hasRole
    /// The note is being locked or moved to the trash, in this window or another one.
    case busy(ItemError)
}

extension ArchiveBlock {
    /// What to tell the user; `nil` for a missing folder, which the apps explain with a way to get one.
    public var message: String? {
        switch self {
        case .noFolder: nil
        case .locked: RefactorText.message(.lockedNote)
        case .hasRole:
            String(
                localized:
                    "The folder has a role, or contains a folder that has one. Assign the role to another folder first."
            )
        case .busy(let error): ItemText.message(error)
        }
    }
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

    /// Whether the action is shown for the item at `path` at all (the cheap part of ``archiveOffer(for:)``, for lists
    /// of many rows): not for the root, an attachment, what is in the archive, or the archive and what holds it.
    public func shouldOfferArchive(_ path: String) -> Bool {
        guard let item = root.item(at: path), !path.isEmpty, item.kind != .attachment else { return false }
        guard let archive = archiveFolder else { return true }
        return !(VaultPath.isDescendant(path, of: archive) || VaultPath.isDescendant(archive, of: path))
    }

    /// What the archive action does for the item at `path`.
    public func archiveOffer(for path: String) -> ArchiveOffer {
        guard shouldOfferArchive(path), let item = root.item(at: path) else { return .hidden }
        if item.isLocked { return .unavailable(.locked) }
        // The folder of new journals has its role also by default.
        let withRole = vault.folderRoles.assigned.map(\.path) + [newJournalsFolder]
        if item.isFolder, withRole.contains(where: { VaultPath.isDescendant($0, of: path) }) {
            return .unavailable(.hasRole)
        }
        guard let archive = archiveFolder else { return .unavailable(.noFolder) }
        // Both ends are checked: the item and the folder it goes to (which may be on its way to the trash).
        if let busy = busyError(for: path) ?? busyError(for: archive) { return .unavailable(.busy(busy)) }
        return .available(folder: archive)
    }

    /// The move of the item into the archive, ready to run (the plan is made when the view shows it, the preview
    /// appears when other notes change); `nil` unless the action is available.
    public func archiveModel(for path: String) -> RefactorModel? {
        guard case .available(let folder) = archiveOffer(for: path) else { return nil }
        let model = moveModel(for: path, into: folder)
        model?.isArchive = true
        return model
    }
}
