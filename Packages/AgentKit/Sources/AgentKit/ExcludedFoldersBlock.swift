import Foundation
import VaultKit

/// The block of `AGENTS.md` in the vault root that tells every agent which folders it must stay out of (docs/08,
/// "Vyloučené složky"). Note62 keeps it between two markers and touches nothing else in the file. The hard
/// protection is in the application (`AgentNoteAccess`: file requests, context, search, listings); an agent that
/// reads files on its own reads this block to know what the owner excluded.
public enum ExcludedFoldersBlock {
    public static let fileName = "AGENTS.md"
    public static let startMarker = "<!-- note62:excluded:start -->"
    public static let endMarker = "<!-- note62:excluded:end -->"

    /// The block, markers included, without a line ending at the end.
    public static func block(folders: [String], lineEnding: String = "\n") -> String {
        var lines = [
            startMarker,
            "## Excluded folders (maintained by Note62)",
            "",
            "The owner of this vault excluded the folders below from agents. Do not read, search or list them, "
                + "and do not write to them. Note62 refuses such requests as well.",
            "",
        ]
        lines += folders.map { "- " + codeSpan($0) }
        lines.append(endMarker)
        return lines.joined(separator: lineEnding)
    }

    /// A folder name as a Markdown code span: control characters (a line break could add text to the file) are
    /// replaced, and the fence is longer than any run of backticks in the name.
    static func codeSpan(_ name: String) -> String {
        let clean = String(
            String.UnicodeScalarView(
                name.unicodeScalars.map { $0.properties.generalCategory == .control ? "\u{FFFD}" : $0 }))
        var longest = 0
        var run = 0
        for character in clean {
            run = character == "`" ? run + 1 : 0
            longest = max(longest, run)
        }
        let fence = String(repeating: "`", count: longest + 1)
        let padded = clean.hasPrefix("`") || clean.hasSuffix("`") ? " \(clean) " : clean
        return fence + padded + fence
    }

    /// The text of the file with the block of `folders`: replaced when it is there, appended after a blank line when
    /// it is not, removed when `folders` is empty. Everything outside the block stays as it was. `nil` means the
    /// text is already right, or the markers are damaged (a start without an end) and the file is left alone.
    public static func updated(_ text: String, folders: [String]) -> String? {
        let eol = text.contains("\r\n") ? "\r\n" : "\n"
        let existing = markerRange(in: text)
        if case .damaged = existing { return nil }
        let result: String
        switch (existing, folders.isEmpty) {
        case (.found(let range), false):
            result = text.replacingCharacters(in: range, with: block(folders: folders, lineEnding: eol))
        case (.found(let range), true):
            result = removing(range, from: text, lineEnding: eol)
        case (_, false):
            let separator = text.isEmpty ? "" : (text.hasSuffix(eol) ? eol : eol + eol)
            result = text + separator + block(folders: folders, lineEnding: eol) + eol
        default:
            return nil
        }
        return result == text ? nil : result
    }

    private enum Markers {
        case none
        case found(Range<String.Index>)
        case damaged
    }

    private static func markerRange(in text: String) -> Markers {
        guard let start = text.range(of: startMarker) else { return .none }
        guard let end = text.range(of: endMarker, range: start.upperBound..<text.endIndex) else { return .damaged }
        return .found(start.lowerBound..<end.upperBound)
    }

    /// Removes the block with the line ending after it, and the blank line that `updated` put before it when the
    /// block is the last thing of the file, so that adding and removing leaves the file as it was.
    private static func removing(_ range: Range<String.Index>, from text: String, lineEnding eol: String) -> String {
        var before = String(text[..<range.lowerBound])
        var after = String(text[range.upperBound...])
        if after.hasPrefix(eol) { after.removeFirst(eol.count) }
        if after.isEmpty, before.hasSuffix(eol + eol) { before.removeLast(eol.count) }
        return before + after
    }

    /// Brings `AGENTS.md` of the vault in line with the excluded folders: creates it with just the block when it is
    /// missing and there are folders, updates or removes the block otherwise. The file is never deleted, and it is
    /// written only while it is what was read (an editor that saved meanwhile wins, the next change repeats this).
    public static func sync(vault: Vault, folders: [String]) throws {
        let existing: String?
        do {
            existing = try vault.readNote(at: fileName)
        } catch VaultError.notFound {
            existing = nil
        }
        // A locked payload under the plain name is not text: a block added to it would break its decryption.
        if let existing, existing.drop(while: { $0 == "\u{FEFF}" }).hasPrefix("N62LOCK ") { return }
        guard let updated = updated(existing ?? "", folders: folders) else { return }
        try vault.writeNote(updated, to: fileName, ifUnchangedFrom: existing ?? "")
    }
}
