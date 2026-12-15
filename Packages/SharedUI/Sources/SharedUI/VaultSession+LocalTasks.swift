import Foundation
import VaultKit

// The role of a folder "Tasks only in notes" (docs/07, "Lokální úkoly"): the tasks of every note in the folder and in
// the folders below it stay out of the overviews, like with `task_scope: local`. The roles are in `vault.json`, shared
// with the other windows and devices; the session only follows them.

extension VaultSession {
    /// True when the folder at `path` itself has the role (not one of its subfolders): the tree marks such a folder.
    public func hasLocalTasks(_ path: String) -> Bool {
        let wanted = VaultPath.normalized(path)
        return enrichmentJob.localTaskFolders.contains { VaultPath.normalized($0) == wanted }
    }

    /// Whether the folder can be given the role or relieved of it: a folder of the tree, not the root.
    public func canChangeLocalTasks(_ path: String) -> Bool {
        guard !path.isEmpty, let item = root.item(at: path) else { return false }
        return item.isFolder || hasLocalTasks(path)
    }

    /// Gives the folder the role "Tasks only in notes" or takes it away, and lets the views read the tasks again.
    public func setLocalTasks(_ path: String, enabled: Bool) throws {
        try vault.setLocalTasks(path, enabled: enabled)
        folderRolesDidChange()
    }
}
