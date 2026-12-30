import Foundation

/// The folder of one vault under `Application Support/Note62/` (state that must not travel with the vault:
/// the index, the sync state, the version history, the history of the agent). The single place that decides the
/// name of the folder: the lowercase UUID.
public enum VaultSupportFolder {
    /// The name of the folder of a vault: the UUID in lowercase.
    public static func name(for vaultID: UUID) -> String { vaultID.uuidString.lowercased() }

    /// How the names of the folders with a sync state (one per user of the server) begin in `sync/`.
    public static let syncStatePrefix = "state-"

    /// The name that older versions used for some of the folders: the UUID as `UUID.uuidString` gives it.
    static func legacyName(for vaultID: UUID) -> String { vaultID.uuidString }

    /// `<applicationSupport>/Note62/<vault UUID in lowercase>`. A folder left by an older version under the
    /// uppercase name is renamed first, so its data is kept. On a file system that ignores case the lowercase
    /// path already finds such a folder and nothing is renamed. The folder of a vault that took the ID `vaultID`
    /// and whose adoption did not finish (``VaultIDAdoption``) is moved here first.
    public static func root(applicationSupport: URL, vaultID: UUID) -> URL {
        let parent = applicationSupport.appendingPathComponent("Note62", isDirectory: true)
        adoptLegacyFolder(in: parent, vaultID: vaultID)
        VaultIDAdoption.moveFolders(adoptedAs: vaultID, in: parent)
        return parent.appendingPathComponent(name(for: vaultID), isDirectory: true)
    }

    /// Brings the uppercase folder of `vaultID` in `parent` (left by an older version) under the lowercase name:
    /// it is renamed when it is the only one, and merged into the lowercase one when both exist (a file system
    /// with case sensitivity). A failure is ignored: what could not be moved stays where it is.
    static func adoptLegacyFolder(in parent: URL, vaultID: UUID) {
        let fileManager = FileManager.default
        let current = parent.appendingPathComponent(name(for: vaultID), isDirectory: true)
        let legacy = parent.appendingPathComponent(legacyName(for: vaultID), isDirectory: true)
        guard legacy.path != current.path, fileManager.fileExists(atPath: legacy.path) else { return }
        if !fileManager.fileExists(atPath: current.path) {
            try? fileManager.moveItem(at: legacy, to: current)
        } else if !isSameItem(legacy, current) {
            merge(legacy, into: current)
        }
    }

    /// Moves what is in `source` and not in `destination` into it, never overwriting. Folders that are in both
    /// are merged the same way; a file that is in both stays in `source`, which is removed only when it is empty.
    static func merge(_ source: URL, into destination: URL) {
        let fileManager = FileManager.default
        for name in (try? fileManager.contentsOfDirectory(atPath: source.path)) ?? [] {
            let from = source.appendingPathComponent(name)
            let to = destination.appendingPathComponent(name)
            if !fileManager.fileExists(atPath: to.path) {
                try? fileManager.moveItem(at: from, to: to)
            } else if isDirectory(from), isDirectory(to) {
                merge(from, into: to)
            }
        }
        if (try? fileManager.contentsOfDirectory(atPath: source.path))?.isEmpty == true {
            try? fileManager.removeItem(at: source)
        }
    }

    private static func isDirectory(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true
    }

    /// Whether both paths are one folder (the two names of it on a file system that ignores case).
    private static func isSameItem(_ first: URL, _ second: URL) -> Bool {
        func number(_ url: URL) -> Int? {
            (try? FileManager.default.attributesOfItem(atPath: url.path))?[.systemFileNumber] as? Int
        }
        guard let a = number(first), let b = number(second) else { return false }
        return a == b
    }
}
