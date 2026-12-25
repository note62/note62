import Foundation
import IndexKit
import MarkdownKit
import VaultKit

/// An editor that shows the body of the note only (the quick note desk, docs/09 "Ikona v menubaru"): its text never
/// holds the frontmatter, and every write puts back the frontmatter the file has at that moment, byte for byte. A
/// change of the frontmatter elsewhere is therefore no change for the editor and is kept by its next save; a change of
/// the body is handled as in any editor (taken in, merged or asked about), shown without the frontmatter.
extension OpenNote {
    /// The frontmatter of `text` (from the opening `---` to the end of the closing line, as the parser of the notes
    /// sees it) and the rest. `front` is empty when the note has none.
    nonisolated static func splitFrontmatter(_ text: String) -> (front: String, body: String) {
        guard let end = MarkdownDocument(text).frontmatter?.location.range.upperBound else { return ("", text) }
        let ns = text as NSString
        let cut = min(end, ns.length)
        return (ns.substring(to: cut), ns.substring(from: cut))
    }

    /// The text the editor shows for the file content `disk` (with `\n` line endings).
    nonisolated static func body(of disk: String) -> String {
        splitFrontmatter(NoteText.withLineFeeds(disk)).body
    }

    /// The frontmatter and the body as one file: the body starts on a line of its own. The body stays the body: when
    /// it starts with a frontmatter block itself (typed in a note that has none), an empty frontmatter goes before
    /// it, so the file never takes a frontmatter the user typed and the editor shows what it saved.
    private nonisolated static func joined(_ front: String, _ body: String) -> String {
        let file = front.isEmpty || body.isEmpty || front.hasSuffix("\n") ? front + body : front + "\n" + body
        guard front.isEmpty, !splitFrontmatter(file).front.isEmpty else { return file }
        return "---\n---\n" + body
    }

    /// Whether two texts are the same file content: compared as bytes after normalizing, so a body whose Unicode
    /// composition changed (`é` as one or two scalars) is a change, as in the guarded writes of the vault.
    private nonisolated static func sameContent(_ left: String, _ right: String, at path: String) -> Bool {
        Array(NoteText.normalized(left, at: path).utf8) == Array(NoteText.normalized(right, at: path).utf8)
    }

    /// Writes the body `text` under the frontmatter the file has now. `expected` is the body the editor last saw: a
    /// file whose body is something else is a change of somebody else and throws ``VaultError/conflict(_:)``.
    /// A file that is gone is made again with the frontmatter it had last (`last`, #1252); a note that had none and
    /// no text yet gets a random stable ID (docs/02, "New notes"). One that is there gets nothing new.
    /// - Returns: the body as it was stored (normalized), what the editor compares the file with later.
    nonisolated static func writeKeepingFrontmatter(
        _ text: String, expected: String, vault: Vault, path: String, last: LastFrontmatter
    ) throws -> String {
        let disk: String
        do {
            disk = try vault.readNote(at: path)
        } catch VaultError.notFound {
            let known = last.front
            let front = known.isEmpty && expected.isEmpty && takesStableID(path) ? StableNoteID.newNote("") : known
            try vault.writeNote(joined(front, text), to: path, ifUnchangedFrom: expected)
            last.front = front
            return NoteText.normalized(text, at: path)
        }
        last.take(disk)
        let lines = NoteText.withLineFeeds(disk)
        let front = splitFrontmatter(lines).front
        guard sameContent(lines, joined(front, expected), at: path) else { throw VaultError.conflict(path) }
        // Checked against the whole file as it was read: a change between the read and the write is not overwritten.
        try vault.writeNote(joined(front, text), to: path, ifUnchangedFrom: disk)
        return NoteText.normalized(text, at: path)
    }

    /// What the editor shows for the file content `disk`: the body when it hides the frontmatter, else all of it.
    func shownText(_ disk: String) -> String {
        hidesFrontmatter ? Self.body(of: disk) : NoteText.withLineFeeds(disk)
    }
}

/// The frontmatter a file had last, shared by the editor (main thread) and its writes (their queue).
final class LastFrontmatter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = ""

    /// `text` is the content of the file; empty when the file is not there or the editor shows the frontmatter.
    init(_ text: String) { take(text) }

    var front: String {
        get { lock.withLock { value } }
        set { lock.withLock { value = newValue } }
    }

    func take(_ file: String) { front = OpenNote.splitFrontmatter(NoteText.withLineFeeds(file)).front }
}
