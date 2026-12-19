import Foundation

// "Show attachment folders in the tree" (Settings › Folders and Roles) is a setting of the vault on this device.

extension VaultSession {
    /// The key of the setting for the vault `id`.
    static func attachmentFoldersKey(vault id: UUID) -> String { "showsAttachmentFolders.\(id.uuidString)" }

    /// The stored value; off until the person turns it on.
    static func storedShowsAttachmentFolders(_ preferences: UserDefaults?, vault id: UUID) -> Bool {
        preferences?.bool(forKey: attachmentFoldersKey(vault: id)) ?? false
    }

    /// Stores the new value and builds the tree again (the open window follows at once).
    func attachmentFoldersDidChange() {
        preferences?.set(showsAttachmentFolders, forKey: Self.attachmentFoldersKey(vault: vault.id))
        rebuildRows()
    }
}
