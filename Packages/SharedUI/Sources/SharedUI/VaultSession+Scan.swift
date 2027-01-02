import Foundation
import LockKit
import VaultKit
import os

// Scanning the vault off the main thread and applying watcher batches to the tree of a `VaultSession`.

extension VaultSession {
    /// Rescans the whole vault.
    public func reload() async {
        let vault = vault
        let (result, journals) = await OffMain.job { (Self.scanAll(vault), JournalStore(vault: vault).marks()) }.value
        refreshLockedFolders()
        followJournals(journals)
        switch result {
        case .success(let tree):
            scanFailure = nil
            setRoot(tree)
        case .failure(let message):
            scanFailure = message
        }
        // A mark that cannot be read is recognized by the folders of the vault, which are known only now.
        if !protection.marks.isComplete { refreshLockedFolders() }
    }

    /// A change of a diagram file, of a folder (it may hold one) or lost events.
    nonisolated static func mayTouchDiagram(_ change: VaultChange) -> Bool {
        switch change {
        case .changed(let path):
            // A protected diagram (`flow.puml.n62lock`) is the diagram under its plain name.
            DiagramFile.isDiagram(LockedAttachment.plainName(of: path) ?? path)
                || CSVFile.isCSV(LockedAttachment.plainName(of: path) ?? path)
                || DataFile.isDataFile(LockedAttachment.plainName(of: path) ?? path)
        case .subtreeChanged, .rescan: true
        }
    }

    /// The shown attachment is closed when it is gone from the tree; one that changed (a synchronization or another app
    /// replaced it) moves `attachmentGeneration`, so that a view with its content (decrypted in memory) loads it again.
    func refreshOpenAttachment(after outcome: Refresh) {
        observers.files.values.forEach { $0(outcome.changes(file:)) }
        guard let shown = openAttachmentPath else { return }
        if root.item(at: shown) == nil {
            // The watcher can see the move to the trash before the move is finished here.
            if items.beingTrashed.contains(where: { VaultPath.isDescendant(shown, of: $0) }) {
                showingWhatIsLeft { openAttachmentPath = nil }
            } else {
                openAttachmentPath = nil
            }
        } else if outcome.changes(file: shown) {
            attachmentGeneration &+= 1
        }
    }

    /// The open note when the tree that was just taken in does not have it but its file is on disk. A batch reads the
    /// disk before its tree is taken in: a note that came back and was opened meanwhile (a folder replaced by a file
    /// and then by the folder again) is missing from that tree. It is not gone: it stays open and selected, and the
    /// batch that reports its return brings it back into the tree (issue 1105).
    func openNoteMissingFromTreeButOnDisk() -> String? {
        guard let open = note.path, root.item(at: open) == nil, Self.isFileOnDisk(vault, open) else { return nil }
        return open
    }

    /// Drops from the selection what the tree does not have, except `kept` (see ``openNoteMissingFromTreeButOnDisk()``).
    func pruneSelection(keeping kept: String?) {
        changeSelection { $0.prune { [root] in root.item(at: $0) != nil || $0 == kept } }
        if let selected = selection, root.item(at: selected) == nil, selected != kept { selection = nil }
    }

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
        /// Folders an event named as changed as a whole (moved, replaced): everything below may be another file.
        var subtrees: [String] = []

        /// The file at `path` itself may have changed: an event named it, or the whole vault was read again (events
        /// were lost). A rescan of its folder alone (a sibling came or went) does not say that.
        func changes(file path: String) -> Bool {
            changedPaths.contains { VaultPath.normalized($0) == VaultPath.normalized(path) } || rescanned.contains("")
                || subtrees.contains { VaultPath.isDescendant(path, of: $0) }
        }

        func affects(_ path: String) -> Bool {
            if changedPaths.contains(where: { VaultPath.normalized($0) == VaultPath.normalized(path) }) { return true }
            return rescanned.contains { VaultPath.isDescendant(path, of: $0) }
        }
    }

    /// A seam for tests: the folders registered for a vault are scanned as if they could not be listed (left out of
    /// the tree and reported as unreadable), without touching the permissions of real files. Keyed by the vault, so
    /// that tests that run side by side do not see each other's folders (the scans run on a dispatch queue, where
    /// task-local values do not arrive).
    enum ScanIO {
        private static let state = OSAllocatedUnfairLock(initialState: [String: Set<String>]())

        static func unreadable(in vault: Vault) -> Set<String> {
            state.withLock { $0[vault.rootURL.path] ?? [] }
        }

        static func setUnreadable(_ folders: Set<String>, in vault: Vault) {
            state.withLock { $0[vault.rootURL.path] = folders.isEmpty ? nil : folders }
        }

        private static let pauses = OSAllocatedUnfairLock(initialState: [String: @Sendable () -> Void]())

        /// Runs off the main actor after a batch of changes has read the disk and before the tree it made is taken
        /// in: a test can hold it there and change the vault meanwhile, as a slow machine does.
        static func afterRefresh(in vault: Vault) {
            let pause = pauses.withLock { $0[vault.rootURL.path] }
            pause?()
        }

        static func setAfterRefresh(_ pause: (@Sendable () -> Void)?, in vault: Vault) {
            pauses.withLock { $0[vault.rootURL.path] = pause }
        }
    }

    private nonisolated static func pruned(_ item: TreeItem, hiding folders: Set<String>) -> TreeItem {
        TreeItem(
            id: item.id, name: item.name, kind: item.kind,
            children: item.children.filter { !folders.contains($0.id) }.map { pruned($0, hiding: folders) })
    }

    /// Scans the vault for the tree that is shown: a folder that cannot be listed is left out and the rest is shown.
    /// Whoever decides what may become readable uses ``scanInventory(_:)`` instead.
    nonisolated static func scanAll(_ vault: Vault) -> ScanResult {
        scanTree(vault, requireComplete: false)
    }

    /// The whole inventory of the vault, or a failure: a folder or file that could not be read leaves notes unseen,
    /// and what they link to cannot be called unused. Decisions that release or cover attachments need this.
    nonisolated static func scanInventory(_ vault: Vault) -> ScanResult {
        scanTree(vault, requireComplete: true)
    }

    private nonisolated static func scanTree(_ vault: Vault, requireComplete: Bool) -> ScanResult {
        do {
            let tree = try vault.scan()
            guard let node = tree.root else {
                return .failure("The vault could not be scanned.")
            }
            let hidden = ScanIO.unreadable(in: vault)
            if requireComplete, !hidden.isEmpty || tree.issues.contains(where: { $0.kind == .unreadable }) {
                return .failure("Part of the vault could not be read.")
            }
            let item = TreeItem(node: node)
            return .success(hidden.isEmpty ? item : pruned(item, hiding: hidden))
        } catch {
            return .failure((error as NSError).localizedDescription)
        }
    }

    /// Applies one batch of watcher changes to the tree. Rescans only the folders that really changed: a
    /// modified note that is already in the tree does not touch the tree at all.
    nonisolated static func refresh(vault: Vault, root: TreeItem, batch: [VaultChange]) -> Refresh {
        defer { ScanIO.afterRefresh(in: vault) }
        var full = false
        var folders = Set<String>()
        var changed: [String] = []
        var subtrees: [String] = []
        var known: Set<String>?  // every file of the tree
        for change in batch {
            switch change {
            case .rescan:
                full = true
            case .subtreeChanged(let path):
                folders.insert(path)
                subtrees.append(path)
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
            return Refresh(result: scanAll(vault), changedPaths: changed, rescanned: [""], subtrees: subtrees)
        }
        var tree = root
        var done: [String] = []
        for path in minimal(folders) {
            guard let updated = rescan(vault: vault, tree: tree, path: path) else {
                return Refresh(result: scanAll(vault), changedPaths: changed, rescanned: [""], subtrees: subtrees)
            }
            tree = updated
            done.append(path)
        }
        return Refresh(result: .success(tree), changedPaths: changed, rescanned: done, subtrees: subtrees)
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

    nonisolated static func isFileOnDisk(_ vault: Vault, _ path: String) -> Bool {
        guard !VaultPath.name(of: path).hasPrefix("."), !vault.isExcluded(path, isDirectory: false) else {
            return false
        }
        var info = stat()
        let full = vault.rootURL.path + "/" + path
        return lstat(full, &info) == 0 && (info.st_mode & S_IFMT) == S_IFREG
    }
}
