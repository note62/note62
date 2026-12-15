import Foundation
import VaultKit

/// Where an index reads the folder with the role Archive from. One index is shared by every window that opens the
/// same database file, and the roles of a vault folder are one store for all of its windows (`Vault.folderRoles`), so
/// a change made in any window is read at once by all of them (docs/07, "Archiv a koš"). The source holds the store
/// weakly: when the last window closes, the folder seen last stays in effect until a window opens the vault again.
final class ArchiveRoleSource: @unchecked Sendable {
    private let lock = NSLock()
    private var handle: FolderRolesHandle?
    private var lastKnown: String?

    init(_ vault: Vault? = nil) { handle = vault?.folderRolesHandle }

    /// Reads the roles of `vault` from now on (the store of the latest opener; it is the same store while any window
    /// of the vault is open).
    func adopt(_ vault: Vault) {
        lock.withLock { handle = vault.folderRolesHandle }
    }

    /// The folder with the role Archive, or `nil` when there is none.
    func folder() -> String? {
        lock.withLock {
            if let roles = handle?.roles { lastKnown = roles[.archive] }
            return lastKnown
        }
    }
}
