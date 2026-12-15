import Foundation
import VaultKit

/// Where an index reads the folder with the role Archive from. One index is shared by every window that opens the
/// same database file, and each window has its own copy of the roles, which only that window keeps current. The
/// source therefore remembers every opener (weakly) and reads from the latest one that is still open, so closing the
/// first window does not leave the index with the roles it stopped following (docs/07, "Archiv a koš").
final class ArchiveRoleSource: @unchecked Sendable {
    private let lock = NSLock()
    private var openers: [FolderRolesHandle] = []
    private var lastKnown: String?

    init(_ vault: Vault? = nil) {
        if let vault { openers = [vault.folderRolesHandle] }
    }

    /// Makes the roles of `vault` the ones to read, as the latest opener.
    func adopt(_ vault: Vault) {
        lock.withLock { openers.append(vault.folderRolesHandle) }
    }

    /// The folder with the role Archive, or `nil` when there is none. When no opener is open any more, the last
    /// folder seen stays in effect.
    func folder() -> String? {
        lock.withLock {
            while let latest = openers.last {
                if let roles = latest.roles {
                    lastKnown = roles[.archive]
                    return lastKnown
                }
                openers.removeLast()
            }
            return lastKnown
        }
    }
}
