import Foundation
import MarkdownKit

/// The stable ID the app gives a note when it writes it (docs/02, "Stable note ID"): a random UUID for a new note and
/// for a note that has none (or an empty one) when an edit saves it. An ID the note has is never rewritten or removed,
/// whatever its value, also when another note has the same one.
public enum StableNoteID {
    /// `text` with `id` when it has no ID; unchanged when it has one or its frontmatter cannot take the key
    /// (``NoteIdentity/settingID(_:in:replacing:)``).
    public static func applying(_ id: UUID, to text: String) -> String {
        NoteIdentity.settingID(id.uuidString.lowercased(), in: text) ?? text
    }

    /// The text of a new note (docs/02, "New notes"): with `id`, a random one unless given. An ID the text already has
    /// (a template, a copied note) is replaced: the new note is another note.
    public static func newNote(_ text: String, id: UUID = UUID()) -> String {
        NoteIdentity.settingID(id.uuidString.lowercased(), in: text, replacing: true) ?? text
    }

    /// Whether `text` has a stable ID.
    public static func hasID(_ text: String) -> Bool {
        if case .valid = NoteIdentity.state(in: text) { return true }
        return false
    }

    /// `new`, the text that replaces `old` (an agent rewrites a note): when `new` has no ID (and an empty key or none),
    /// it keeps the ID of `old`. An ID in `new` stays, also another one (an ID changed on purpose).
    public static func keepingID(of old: String, in new: String) -> String {
        guard case .missing = NoteIdentity.state(in: new), case .valid(let id) = NoteIdentity.state(in: old) else {
            return new
        }
        return NoteIdentity.settingID(id, in: new) ?? new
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
}
