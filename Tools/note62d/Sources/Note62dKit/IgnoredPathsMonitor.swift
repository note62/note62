import Foundation
import VaultKit

/// Sees the changes of what the watcher of the vault does not report. The watcher leaves out the paths of the ignore
/// rules (`.note62/settings.json`, and the built-in ones such as `.git`), because the index and the user interface do
/// not want them. WebDAV serves them all the same (the rules say what is indexed, not what the vault holds), so a
/// client that asks for the changes would be told "nothing" about them. This compares the ignored part of the tree with
/// the last look and writes the differences into the log of changes. It looks at most once per `interval`, when a
/// client asks, so the answer to that question is never older than that.
actor IgnoredPathsMonitor {
    private let vault: Vault
    private let store: DAVStore
    private let changes: ChangeLog
    private let interval: TimeInterval
    private var snapshot: [String: String]?
    private var lastLook = Date.distantPast

    init(vault: Vault, store: DAVStore, changes: ChangeLog, interval: TimeInterval = 1) {
        self.vault = vault
        self.store = store
        self.changes = changes
        self.interval = interval
    }

    /// Writes what changed in the ignored part since the last look into the log. The first look only takes the
    /// picture: no cursor older than it can exist. `force` looks whatever the last look was (a listing of the root,
    /// which no folder version may be given out before).
    func refresh(now: Date = Date(), force: Bool = false) async {
        guard force || now.timeIntervalSince(lastLook) >= interval || snapshot == nil else { return }
        lastLook = now
        let vault = vault
        let store = store
        let current = await Task.detached { Self.scan(vault: vault, store: store) }.value
        defer { snapshot = current }
        guard let previous = snapshot else {
            // Nothing is known of what happened before this look: no folder is vouched for until it is seen again.
            store.folderVersions.changedEverything()
            return
        }
        var paths = Set<String>()
        for (path, stamp) in current where previous[path] != stamp { paths.insert(path) }
        for path in previous.keys where current[path] == nil { paths.insert(path) }
        // The watcher does not report these, so their folders get their new versions here.
        for path in paths { store.recordExternalChange(path.hasSuffix("/") ? String(path.dropLast()) : path) }
        if !paths.isEmpty { await changes.record(paths.sorted()) }
    }

    /// The ignored entries that clients can see, with their versions. A folder that cannot be read gets a version
    /// of its own, so that it turning readable or not is a change too.
    static func scan(vault: Vault, store: DAVStore) -> [String: String] {
        var result: [String: String] = [:]
        let fileManager = FileManager.default
        func visit(_ folder: String) {
            let url = vault.rootURL.appendingPathComponent(folder)
            guard let names = try? fileManager.contentsOfDirectory(atPath: url.path) else {
                if !folder.isEmpty { result[folder + "/"] = "unreadable" }
                return
            }
            for name in names where !name.hasPrefix(DAVStore.temporaryPrefix) {
                let path = folder.isEmpty ? name : folder + "/" + name
                guard store.isVisible(path),
                    let values = try? fileManager.attributesOfItem(atPath: url.appendingPathComponent(name).path),
                    let type = values[.type] as? FileAttributeType,
                    type == .typeRegular || type == .typeDirectory
                else { continue }
                let isDirectory = type == .typeDirectory
                if vault.isExcluded(path, isDirectory: isDirectory) {
                    let size = (values[.size] as? NSNumber)?.int64Value ?? 0
                    let modified = (values[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
                    let node = (values[.systemFileNumber] as? NSNumber)?.uint64Value ?? 0
                    result[path] = "\(isDirectory ? "d" : "f")-\(size)-\(modified.bitPattern)-\(node)"
                }
                if isDirectory { visit(path) }
            }
        }
        visit("")
        return result
    }
}
