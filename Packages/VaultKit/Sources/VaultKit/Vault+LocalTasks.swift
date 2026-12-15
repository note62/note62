import Foundation

extension Vault {
    /// Folders whose tasks stay in their notes (docs/07, "Lokální úkoly"): the role "Tasks only in notes". It covers
    /// the subfolders too; see ``FolderRoles/isInLocalTaskFolder(_:)``.
    public var localTaskFolders: [String] { folderRoles.localTaskFolders }

    /// Gives the folder `path` the role "Tasks only in notes", or takes it away, and writes `vault.json`. Any number
    /// of folders may have the role; it moves with the folder and ends when the folder goes to the trash.
    /// - Throws: ``VaultError/notFound(_:)`` when the folder does not exist, ``VaultError/invalidPath(_:)`` for a
    ///   path that cannot be a role folder (root, hidden, `..`, a file), ``VaultError/symbolicLink(_:)``.
    public func setLocalTasks(_ path: String, enabled: Bool) throws {
        try updateFolderRoles { roles in
            // Taking the role away needs no folder: one that went away outside the app can still be cleaned up.
            if enabled {
                let url = try url(for: path)
                switch FileKind.of(path: url.path) {
                case .directory: break
                case .missing: throw VaultError.notFound(path)
                default: throw VaultError.invalidPath(path)
                }
            }
            try roles.setLocalTasks(enabled ? actualSpelling(of: path) : path, enabled: enabled)
        }
    }
}
