import Foundation
import VaultKit

/// Where an index reads the folder with the role Archive (and the folders with the role "Tasks only in notes") from.
/// One index is shared by every window that opens the same database file, and the roles of a vault folder are one
/// store for all of its windows (`Vault.folderRoles`), so a change made in any window is read at once by all of them
/// (docs/07, "Archiv a koš"). The source holds the store weakly: when the last window closes, the folders seen last
/// stay in effect until a window opens the vault again.
final class ArchiveRoleSource: @unchecked Sendable {
    private let lock = NSLock()
    private var handle: FolderRolesHandle?
    private var lastKnown: String?
    private var lastKnownLocal: [String]
    private var rootURL: URL?

    /// The folder is known from the start, so an index that outlives the vault it was opened with (the CLI keeps
    /// only the index) still leaves the archive out.
    init(_ vault: Vault? = nil) {
        handle = vault?.folderRolesHandle
        lastKnown = vault?.folderRoles[.archive]
        lastKnownLocal = vault?.folderRoles.localTaskFolders ?? []
        rootURL = vault?.rootURL
    }

    /// Reads the roles of `vault` from now on (the store of the latest opener; it is the same store while any window
    /// of the vault is open).
    func adopt(_ vault: Vault) {
        let roles = vault.folderRoles
        lock.withLock {
            handle = vault.folderRolesHandle
            lastKnown = roles[.archive]
            lastKnownLocal = roles.localTaskFolders
            rootURL = vault.rootURL
        }
    }

    /// The folder of the templates (`settings.json`, docs/03), read each time so that a change shows at once.
    func templatesFolder() -> String? {
        guard let url = lock.withLock({ rootURL }) else { return nil }
        let file = url.appendingPathComponent(Vault.metadataFolderName).appendingPathComponent("settings.json")
        // Never through a link, like every read of the settings.
        let attributes = try? FileManager.default.attributesOfItem(atPath: file.path)
        guard attributes?[.type] as? FileAttributeType == .typeRegular, let data = try? Data(contentsOf: file),
            data.count <= 1_000_000
        else { return VaultSettings.defaultTemplatesFolder }
        return VaultSettings(json: data).templatesFolder
    }

    /// The folder with the role Archive, or `nil` when there is none.
    func folder() -> String? {
        lock.withLock {
            if let roles = handle?.roles { lastKnown = roles[.archive] }
            return lastKnown
        }
    }

    /// The folders with the role "Tasks only in notes" (docs/07, "Lokální úkoly"), followed the same way.
    func localTaskFolders() -> [String] {
        lock.withLock {
            if let roles = handle?.roles { lastKnownLocal = roles.localTaskFolders }
            return lastKnownLocal
        }
    }
}
