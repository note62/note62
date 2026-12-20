import SyncKit

/// The part of `.note62/` that clients may reach: what the synchronization of locked notes needs (docs/13, docs/16).
/// Everything else below `.note62/` stays hidden, as before.
///
/// Files (plain names `[A-Za-z0-9._-]+.json`, as the sync client writes them):
/// - `.note62/locked.json`
/// - `.note62/lock-journal/<name>.json` and `.note62/lock-journal/acks/<name>.json`
/// - `.note62/lock-keys/<name>.json`
/// - `.note62/locked-folders/<name>.json`
/// - `.note62/vault-id.json`, the shared ID of the vault (#1008): it can only be created, never replaced or deleted
///   (``isVaultIDFile(_:)``)
///
/// The folders on the way exist for the clients (they are listed and can be found), but they cannot be deleted,
/// moved over or replaced by a file.
enum LockMetadata {
    private static let folderComponents: [[String]] = [
        [".note62"], [".note62", "lock-journal"], [".note62", "lock-journal", "acks"], [".note62", "lock-keys"],
        [".note62", "locked-folders"],
    ]
    private static let folderOfFiles: Set<String> = ["lock-journal", "lock-keys", "locked-folders"]

    /// One of the folders clients can see below `.note62/` (or `.note62` itself).
    static func isFolder(_ parts: [String]) -> Bool { folderComponents.contains(parts) }

    /// A file of the lock state that clients may read, write and delete.
    static func isFile(_ parts: [String]) -> Bool {
        guard parts.first == ".note62" else { return false }
        switch parts.count {
        case 2: return parts[1] == "locked.json" || isVaultIDFile(parts)
        case 3: return folderOfFiles.contains(parts[1]) && isPlainName(parts[2])
        case 4: return parts[1] == "lock-journal" && parts[2] == "acks" && isPlainName(parts[3])
        default: return false
        }
    }

    static func isAllowed(_ parts: [String]) -> Bool { isFolder(parts) || isFile(parts) }

    /// `.note62/vault-id.json` (`SyncedMetadata.vaultIDFile`): the ID every client adopts. Whoever is first writes
    /// it; after that it stays, so a client cannot move the vault to another ID.
    static func isVaultIDFile(_ parts: [String]) -> Bool { parts == vaultIDFileParts }

    private static let vaultIDFileParts = SyncedMetadata.vaultIDFile.split(separator: "/").map(String.init)

    /// Does the path lie in `.note62/` (in any spelling the file system treats alike)?
    static func isInside(_ keys: [String]) -> Bool { keys.first == DAVStore.key(DAVStore.metadataName) }

    private static func isPlainName(_ name: String) -> Bool {
        name.hasSuffix(".json") && name.count > 5 && !name.hasPrefix(".")
            && name.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "-_.".contains($0)) }
    }
}
