import Foundation

/// The folder of one vault under `Application Support/Note62/` (state that must not travel with the vault:
/// the index, the sync state, the version history, the history of the agent). The single place that decides the
/// name of the folder: the lowercase UUID.
public enum VaultSupportFolder {
    /// The name of the folder of a vault: the UUID in lowercase.
    public static func name(for vaultID: UUID) -> String { vaultID.uuidString.lowercased() }

    /// The name that older versions used for some of the folders: the UUID as `UUID.uuidString` gives it.
    static func legacyName(for vaultID: UUID) -> String { vaultID.uuidString }

    /// `<applicationSupport>/Note62/<vault UUID in lowercase>`. A folder left by an older version under the
    /// uppercase name is renamed first, so its data is kept. On a file system that ignores case the lowercase
    /// path already finds such a folder and nothing is renamed.
    public static func root(applicationSupport: URL, vaultID: UUID) -> URL {
        let parent = applicationSupport.appendingPathComponent("Note62", isDirectory: true)
        adoptLegacyFolder(in: parent, vaultID: vaultID)
        return parent.appendingPathComponent(name(for: vaultID), isDirectory: true)
    }

    /// Renames the uppercase folder of `vaultID` in `parent` to the lowercase name when only that one exists.
    /// A failure is ignored: the vault then simply starts with fresh state, which is rebuilt or reset.
    static func adoptLegacyFolder(in parent: URL, vaultID: UUID) {
        let fileManager = FileManager.default
        let current = parent.appendingPathComponent(name(for: vaultID), isDirectory: true)
        let legacy = parent.appendingPathComponent(legacyName(for: vaultID), isDirectory: true)
        // Both names are the same on a file system without case sensitivity; there is nothing to rename then.
        guard legacy.path != current.path, !fileManager.fileExists(atPath: current.path),
            fileManager.fileExists(atPath: legacy.path)
        else { return }
        try? fileManager.moveItem(at: legacy, to: current)
    }
}
