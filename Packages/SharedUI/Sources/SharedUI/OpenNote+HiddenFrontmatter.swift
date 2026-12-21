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

    /// The frontmatter and the body as one file: the body starts on a line of its own.
    private nonisolated static func joined(_ front: String, _ body: String) -> String {
        front.isEmpty || body.isEmpty || front.hasSuffix("\n") ? front + body : front + "\n" + body
    }

    /// Writes the body `text` under the frontmatter the file has now. `expected` is the body the editor last saw: a
    /// file whose body is something else is a change of somebody else and throws ``VaultError/conflict(_:)``.
    /// A note the write creates gets a random stable ID (docs/02, "New notes"); one that is there gets nothing new.
    /// - Returns: the body as it was stored (normalized), what the editor compares the file with later.
    nonisolated static func writeKeepingFrontmatter(
        _ text: String, expected: String, vault: Vault, path: String
    ) throws -> String {
        let disk: String
        do {
            disk = try vault.readNote(at: path)
        } catch VaultError.notFound {
            let created =
                expected.isEmpty && takesStableID(path) && !StableNoteID.hasID(text) ? StableNoteID.newNote(text) : text
            try vault.writeNote(created, to: path, ifUnchangedFrom: expected)
            return NoteText.normalized(text, at: path)
        }
        let lines = NoteText.withLineFeeds(disk)
        let front = splitFrontmatter(lines).front
        let found = NoteText.normalized(lines, at: path)
        let kept: String
        if found == NoteText.normalized(joined(front, expected), at: path) {
            kept = front
        } else if found == NoteText.normalized(expected, at: path) {
            // The body the editor saved starts with a frontmatter block itself (typed in a note that had none): it
            // was stored as it is, and it is the frontmatter of the file from now on.
            kept = ""
        } else {
            throw VaultError.conflict(path)
        }
        // Checked against the whole file as it was read: a change between the read and the write is not overwritten.
        try vault.writeNote(joined(kept, text), to: path, ifUnchangedFrom: disk)
        return NoteText.normalized(text, at: path)
    }

    /// What the editor shows for the file content `disk`: the body when it hides the frontmatter, else all of it.
    func shownText(_ disk: String) -> String {
        hidesFrontmatter ? Self.body(of: disk) : NoteText.withLineFeeds(disk)
    }
}
