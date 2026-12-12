import Foundation
import VaultKit

/// What the Info tab of the right panel shows about the open note.
public struct NoteInfo: Equatable, Sendable {
    public var path: String
    public var created: Date?
    public var modified: Date?
    /// Size of the file in bytes (nil when it cannot be read).
    public var size: Int64?
    /// The note is a locked (encrypted) file (docs/16).
    public var isEncrypted: Bool
}

/// A tag of the vault with the number of notes that have it.
public struct VaultTag: Identifiable, Hashable, Sendable {
    public var name: String
    public var noteCount: Int
    public var id: String { name.lowercased() }
}

extension VaultSession {
    /// The file facts of the note at `path`: dates and size from the file system.
    public func noteInfo(for path: String) -> NoteInfo {
        let url = vault.rootURL.appendingPathComponent(path)
        let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
        return NoteInfo(
            path: path, created: attributes?[.creationDate] as? Date, modified: attributes?[.modificationDate] as? Date,
            size: (attributes?[.size] as? NSNumber)?.int64Value, isEncrypted: isLockedPath(path))
    }

    /// The tags of the whole vault with the number of notes, most used first.
    public func vaultTags() async -> [VaultTag] {
        guard let index, let tags = try? await index.tags() else { return [] }
        return tags.map { VaultTag(name: $0.name, noteCount: $0.noteCount) }
            .sorted { ($1.noteCount, $0.name.lowercased()) < ($0.noteCount, $1.name.lowercased()) }
    }
}
