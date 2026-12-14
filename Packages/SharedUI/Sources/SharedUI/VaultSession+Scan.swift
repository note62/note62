import Foundation
import VaultKit

// Scanning the vault off the main thread and applying watcher batches to the tree of a `VaultSession`.

extension VaultSession {
    enum ScanResult: Sendable {
        case success(TreeItem)
        case failure(String)
    }

    struct Refresh: Sendable {
        var result: ScanResult
        /// `.changed` paths of the batch.
        var changedPaths: [String] = []
        /// Folders that were rescanned (`""` for the whole vault).
        var rescanned: [String] = []

        /// The file at `path` itself may have changed: an event named it, or the whole vault was read again (events
        /// were lost). A rescan of its folder alone (a sibling came or went) does not say that.
        func changes(file path: String) -> Bool {
            changedPaths.contains { VaultPath.normalized($0) == VaultPath.normalized(path) } || rescanned.contains("")
        }

        func affects(_ path: String) -> Bool {
            if changedPaths.contains(where: { VaultPath.normalized($0) == VaultPath.normalized(path) }) { return true }
            return rescanned.contains { VaultPath.isDescendant(path, of: $0) }
        }
    }

    nonisolated static func scanAll(_ vault: Vault) -> ScanResult {
        do {
            let tree = try vault.scan()
            guard let node = tree.root else {
                return .failure("The vault could not be scanned.")
            }
            return .success(TreeItem(node: node))
        } catch {
            return .failure((error as NSError).localizedDescription)
        }
    }

    /// Applies one batch of watcher changes to the tree. Rescans only the folders that really changed: a
    /// modified note that is already in the tree does not touch the tree at all.
    nonisolated static func refresh(vault: Vault, root: TreeItem, batch: [VaultChange]) -> Refresh {
        var full = false
        var folders = Set<String>()
        var changed: [String] = []
        var known: Set<String>?  // every file of the tree
        for change in batch {
            switch change {
            case .rescan:
                full = true
            case .subtreeChanged(let path):
                folders.insert(path)
            case .changed(let path):
                changed.append(path)
                let files = known ?? root.filePaths
                known = files
                if isFileOnDisk(vault, path) != files.contains(VaultPath.normalized(path)) {
                    folders.insert(VaultPath.parent(of: path))
                }
            }
        }
        if full || folders.contains("") {
            return Refresh(result: scanAll(vault), changedPaths: changed, rescanned: [""])
        }
        var tree = root
        var done: [String] = []
        for path in minimal(folders) {
            guard let updated = rescan(vault: vault, tree: tree, path: path) else {
                return Refresh(result: scanAll(vault), changedPaths: changed, rescanned: [""])
            }
            tree = updated
            done.append(path)
        }
        return Refresh(result: .success(tree), changedPaths: changed, rescanned: done)
    }

    /// Drops paths that lie below another path of the set.
    nonisolated static func minimal(_ folders: Set<String>) -> [String] {
        let sorted = folders.sorted { VaultPath.components($0).count < VaultPath.components($1).count }
        var kept: [String] = []
        for path in sorted where !kept.contains(where: { VaultPath.isDescendant(path, of: $0) }) {
            kept.append(path)
        }
        return kept
    }

    private nonisolated static func rescan(vault: Vault, tree: TreeItem, path: String) -> TreeItem? {
        guard let scanned = try? vault.scan(subtree: path) else { return nil }
        let replacement = scanned.root.map { TreeItem(node: $0) }
        return tree.replacing(path: path, with: replacement)
    }

    private nonisolated static func isFileOnDisk(_ vault: Vault, _ path: String) -> Bool {
        guard !VaultPath.name(of: path).hasPrefix("."), !vault.isExcluded(path, isDirectory: false) else {
            return false
        }
        var info = stat()
        let full = vault.rootURL.path + "/" + path
        return lstat(full, &info) == 0 && (info.st_mode & S_IFMT) == S_IFREG
    }
}
