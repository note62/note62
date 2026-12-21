import Crypto
import Foundation
import MarkdownKit

/// The stable ID the app gives a note when it writes it (docs/02, "Stable note ID"). A new note gets a random ID; a
/// note that has none, or one that is not valid, or a copy that holds the ID of another note gets one derived from its
/// path, so that two devices that save the same file give it the same bytes. The vault ID is not used: it may still
/// differ between devices.
public enum StableNoteID {
    /// The namespace of the derived IDs (UUIDv5, RFC 9562).
    static let namespace = UUID(uuidString: "5b0e6f1c-3d2a-4c8e-9f71-2a6d8b4e0c93")!

    /// The ID of a note at `path` that has no valid one.
    public static func derived(path: String) -> UUID {
        version5("path:" + Keys.path(path))
    }

    /// The new ID of a copy at `path` whose ID `old` belongs to a note whose path sorts first.
    public static func derived(replacing old: UUID, path: String) -> UUID {
        version5("copy:" + old.uuidString.lowercased() + ":" + Keys.path(path))
    }

    /// The ID the note at `path` keeps or takes, by the text alone: its valid ID, else the one derived from its path.
    public static func candidate(for text: String, path: String) -> UUID {
        if case .valid(let id) = NoteIdentity.state(in: text) { return id }
        return derived(path: path)
    }

    /// `id`, or a new one when a note at another path that sorts first (by the bytes of the path key, as the index
    /// orders, ``VaultIndex/note(stableID:)``) holds it too. `holders` are the paths the index knows with `id`.
    public static func resolving(_ id: UUID, path: String, holders: [String]) -> UUID {
        let own = Keys.path(path)
        let first = holders.map(Keys.path).filter { $0 != own }.min {
            Array($0.utf8).lexicographicallyPrecedes($1.utf8)
        }
        guard let first, Array(first.utf8).lexicographicallyPrecedes(own.utf8) else { return id }
        return derived(replacing: id, path: path)
    }

    /// `text` with `id`; unchanged when its frontmatter cannot take the key (``NoteIdentity/settingID(_:in:)``).
    public static func applying(_ id: UUID, to text: String) -> String {
        NoteIdentity.settingID(id, in: text) ?? text
    }

    /// The text of a new note: with a random ID.
    public static func newNote(_ text: String) -> String {
        applying(UUID(), to: text)
    }

    static func version5(_ name: String, in namespace: UUID = namespace) -> UUID {
        var data = withUnsafeBytes(of: namespace.uuid) { Data($0) }
        data.append(Data(name.utf8))
        var bytes = Array(Insecure.SHA1.hash(data: data).prefix(16))
        bytes[6] = (bytes[6] & 0x0F) | 0x50
        bytes[8] = (bytes[8] & 0x3F) | 0x80
        return UUID(
            uuid: (
                bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7], bytes[8], bytes[9],
                bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]
            ))
    }
}
