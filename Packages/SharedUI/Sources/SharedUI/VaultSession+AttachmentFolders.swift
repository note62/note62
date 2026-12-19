import Foundation

// "Show attachment folders in the tree" (Settings › Folders and Roles) is a setting of the vault on this device.
// Every window of the vault follows it at once.

extension VaultSession {
    /// The started sessions, to tell the other windows of a vault when the setting changes (weakly held).
    private static let attachmentFolderSessions = NSHashTable<VaultSession>.weakObjects()

    /// The key of the setting for the vault `id`.
    static func attachmentFoldersKey(vault id: UUID) -> String { "showsAttachmentFolders.\(id.uuidString)" }

    /// The stored value; off until the person turns it on.
    static func storedShowsAttachmentFolders(_ preferences: UserDefaults?, vault id: UUID) -> Bool {
        preferences?.bool(forKey: attachmentFoldersKey(vault: id)) ?? false
    }

    /// Makes this session follow the setting when another window of the same vault changes it.
    func observeAttachmentFolders() {
        Self.attachmentFolderSessions.add(self)
    }

    /// Stores the new value, builds the tree again (the open window follows at once) and passes the value on to the
    /// other windows of the vault.
    func attachmentFoldersDidChange() {
        preferences?.set(showsAttachmentFolders, forKey: Self.attachmentFoldersKey(vault: vault.id))
        rebuildRows()
        let followers = Self.attachmentFolderSessions.allObjects.filter {
            $0 !== self && $0.vault.id == vault.id && $0.preferences === preferences
        }
        for other in followers where other.showsAttachmentFolders != showsAttachmentFolders {
            other.showsAttachmentFolders = showsAttachmentFolders
        }
    }
}
