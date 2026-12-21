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

    /// The text of a new note (docs/02, "New notes"): with `id`, a random one unless given. An ID the text already has
    /// (a template, a copied note) is replaced: the new note is another note.
    public static func newNote(_ text: String, id: UUID = UUID()) -> String {
        applying(id, to: text)
    }

    /// Whether `text` has a valid stable ID.
    public static func hasValidID(_ text: String) -> Bool {
        if case .valid = NoteIdentity.state(in: text) { return true }
        return false
    }

    /// `new`, the text that replaces `old` (an agent rewrites a note): when `new` has no valid ID, it keeps the valid ID
    /// of `old`. A valid ID in `new` stays, also another one (an ID changed on purpose).
    public static func keepingID(of old: String, in new: String) -> String {
        if hasValidID(new) { return new }
        guard case .valid(let id) = NoteIdentity.state(in: old) else { return new }
        return applying(id, to: new)
    }

    /// The 0-based `line` of `text` as it is in ``newNote(_:id:)`` with `id`: moved past the lines the ID adds above
    /// it (the caret line of a template).
    public static func line(_ line: Int, inNewNote text: String, id: UUID) -> Int {
        self.line(line, of: text, in: newNote(text, id: id))
    }

    /// The 0-based `line` of `text` in `changed`, the same text with its stable ID set (lines added or removed in the
    /// frontmatter): a line below the change moves by the lines it added.
    public static func line(_ line: Int, of text: String, in changed: String) -> Int {
        let old = text.components(separatedBy: "\n")
        let new = changed.components(separatedBy: "\n")
        let first =
            zip(old, new).enumerated().first { $0.element.0 != $0.element.1 }?.offset ?? min(old.count, new.count)
        return line >= first ? line + new.count - old.count : line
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
