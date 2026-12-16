import Foundation
import VaultKit

/// A file (or a link, or something else that is not a folder) in the trash of the vault.
public struct TrashItem: Sendable, Equatable {
    /// Path under the vault root, starting with `.trash/`.
    public var trashPath: String
    /// Where the file was before it was trashed (`.trash/Notes/a.md` came from `Notes/a.md`; a numeric suffix added
    /// because of a name collision, `a 2.md`, stays in the name).
    public var originalPath: String
    /// The path the file really had before it was trashed, when the trash noted it; it differs from
    /// ``originalPath`` when the name was taken in the trash and the file got a numeric suffix. `nil` for an item
    /// trashed before the path was noted.
    public var recordedOrigin: String?
    public var size: Int64
    /// When the file got into the trash: the moment `Vault.moveToTrash` noted for it or for the folder it was in,
    /// or when it was first seen there (a trash without a note, a file put there by hand).
    public var trashedAt: Date
    /// What a deletion checks again before it removes anything.
    public var entry: TrashEntry

    public var isFile: Bool { entry.kind == .file }

    /// Whether the item is a copy of the note at `path`: by the path it had when it was trashed, or, when that was
    /// not noted, by its name in the trash (nothing is guessed from a numeric suffix). Letter case counts: on a
    /// case-sensitive volume `Secret.md` and `secret.md` are different notes, and a lock of one must not delete the
    /// other.
    public func isCopy(of path: String) -> Bool {
        VaultPath.normalized(recordedOrigin ?? originalPath) == VaultPath.normalized(path)
    }

    init(entry: TrashEntry) {
        self.entry = entry
        trashPath = entry.path
        // By components, not by characters: a `/` followed by a combining mark is one `Character`.
        originalPath = VaultPath.components(entry.path).dropFirst().joined(separator: "/")
        recordedOrigin = entry.origin
        size = entry.size
        trashedAt = entry.trashedAt
    }
}

/// The vault trash `.trash/` (`docs/06-sync.md`): what synchronization removes locally ends here (and in the
/// history), and what lies there longer than `retentionDays` (30) is emptied. The trash is local and is not
/// synchronized, because VaultKit ignores `.trash/` on purpose.
///
/// Walking, restoring and deleting are done by VaultKit (`Vault.listTrash`, `restoreFromTrash`, `deleteFromTrash`),
/// by descriptors opened without following links.
public struct VaultTrash: Sendable {
    private let vault: Vault
    public let retentionDays: Int

    public init(vault: Vault, retentionDays: Int = 30) {
        self.vault = vault
        self.retentionDays = retentionDays
    }

    /// All files in the trash, newest first. What has no note of its moment yet is first seen at `now`.
    public func items(now: Date = Date()) throws -> [TrashItem] {
        try vault.listTrash(now: now).map(TrashItem.init(entry:))
    }

    /// Moves the file back. When something is at the original path now, the file comes back as
    /// `name (obnoveno).ext` (numbered if needed); nothing is overwritten. Returns the path it has now.
    @discardableResult
    public func restore(_ item: TrashItem) throws -> String {
        guard item.isFile else { throw VaultError.invalidPath(item.trashPath) }
        let parts = VaultPath.components(item.originalPath)
        guard !parts.isEmpty, !parts.contains(".."), !parts.contains("."), parts[0] != Vault.metadataFolderName else {
            throw VaultError.invalidPath(item.originalPath)
        }
        for counter in 0..<1000 {
            let path = counter == 0 ? item.originalPath : Self.numbered(item.originalPath, counter)
            do {
                // One atomic rename: when the name is taken (also a moment ago) it fails and nothing is replaced.
                try vault.restoreFromTrash(item.trashPath, to: path)
                vault.removeEmptyTrashFolders()
                return path
            } catch VaultError.alreadyExists {
                continue
            }
        }
        throw VaultError.noFreeName(item.originalPath)
    }

    /// Deletes one item for good (the "Smazat natrvalo" action), if it is still the one that was listed. Returns
    /// whether it was deleted.
    @discardableResult
    public func deletePermanently(_ item: TrashItem) throws -> Bool {
        try vault.deleteFromTrash(item.entry, requireRecord: false)
    }

    /// Deletes what has been in the trash for more than `retentionDays` (counted from `now`). Returns the number
    /// of items. `shouldContinue` is asked before each deletion (the window was closed). An item that is not the
    /// listed one any more is skipped. A failure does not stop the others; the first one is thrown at the end.
    @discardableResult
    public func emptyExpired(now: Date = Date(), shouldContinue: @Sendable () -> Bool = { true }) throws -> Int {
        let limit = now.addingTimeInterval(-Double(retentionDays) * 86400)
        return try delete(
            try items(now: now).filter { $0.trashedAt < limit }, requireRecord: true, shouldContinue: shouldContinue)
    }

    /// Deletes exactly `items`, the list the user confirmed (the "Vysypat koš" action); whatever came into the trash
    /// since is left. Returns the number of items deleted.
    @discardableResult
    public func emptyAll(_ items: [TrashItem]) throws -> Int {
        try delete(items, requireRecord: false, shouldContinue: { true })
    }

    /// One lock for the whole list; the identity is checked per item. By age (`requireRecord`) an item needs a valid
    /// record of its moment; what the user confirmed by name does not.
    private func delete(
        _ doomed: [TrashItem], requireRecord: Bool, shouldContinue: @Sendable () -> Bool
    ) throws -> Int {
        let result = vault.deleteFromTrash(
            doomed.map(\.entry), requireRecord: requireRecord, shouldContinue: shouldContinue)
        if let failure = result.failure { throw failure }
        return result.deleted
    }

    private static func numbered(_ path: String, _ counter: Int) -> String {
        var parts = VaultPath.components(path)
        let name = parts.popLast() ?? path
        let label = counter == 1 ? " (obnoveno)" : " (obnoveno \(counter))"
        let numberedName: String
        if let dot = name.unicodeScalars.lastIndex(of: "."), dot != name.unicodeScalars.startIndex {
            numberedName = String(name.unicodeScalars[..<dot]) + label + String(name.unicodeScalars[dot...])
        } else {
            numberedName = name + label
        }
        return (parts + [numberedName]).joined(separator: "/")
    }
}
