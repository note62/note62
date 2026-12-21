import Foundation

/// What a note says about its stable ID (docs/02, "Stabilní ID poznámky"): the `note62-id` key of the frontmatter.
public enum NoteIDState: Sendable, Hashable {
    /// No `note62-id` key (or no frontmatter at all).
    case missing
    /// One `note62-id` key with a UUID as its value.
    case valid(UUID)
    /// The key is there, but its value is no UUID (a number, a list, empty text), it is repeated, or the YAML cannot
    /// be read. Treated like a missing ID; the app writes a new one the next time it saves the note.
    case invalid
}

extension Frontmatter {
    /// The key of the stable ID of a note. Namespaced, so that a property `id` of the user is never touched.
    public static let noteIDKey = "note62-id"

    /// The state of the stable ID. The key lines are read from the text, so a repeated key (which makes the YAML
    /// invalid) is found as well; a key that does not start a line (a flow mapping, `{note62-id: …}`) is read from the
    /// parsed entries.
    public var noteIDState: NoteIDState {
        let lines = noteIDKeyLines
        let parsed = error == nil ? entries.last(where: { $0.key == Self.noteIDKey }) : nil
        guard !lines.isEmpty || parsed != nil else { return .missing }
        guard error == nil, lines.count <= 1, let entry = parsed, entry.scalarStyle != .block,
            case .string(let text) = entry.value, let id = Self.noteID(from: text),
            keyLine(entry.line)?.contains(text) == true
        else { return .invalid }
        return .valid(id)
    }

    /// The stable ID when it is valid.
    public var noteID: UUID? {
        if case .valid(let id) = noteIDState { return id }
        return nil
    }

    /// The lines (0-based, in the note) on which a top level `note62-id` key starts, in the order of the text.
    public var noteIDKeyLines: [Int] {
        let lines = yamlLines
        let indent = rootIndent
        var result: [Int] = []
        for (offset, line) in lines.enumerated() {
            let rest = line.dropFirst(indent)
            guard line.prefix(indent).allSatisfy({ $0 == " " }), Self.startsNoteIDKey(rest) else { continue }
            result.append(yamlStartLine + offset)
        }
        return result
    }

    /// The indentation of the top level: a mapping may be indented as a whole; its keys are the lines with the
    /// indentation of the first entry, a deeper line belongs to a nested value.
    var rootIndent: Int {
        yamlLines.first { Self.isEntryLine($0) }.map { $0.prefix { $0 == " " }.count } ?? 0
    }

    /// The lines the app does not show (the editor) or count (words, search): the line of a valid ID, or the whole
    /// frontmatter when the ID is everything in it. Nil when nothing is hidden (no ID, or one that is not valid: the
    /// user sees what is wrong; or one in a flow mapping, which may share its line with other properties).
    public var hiddenNoteIDLines: ClosedRange<Int>? {
        guard case .valid = noteIDState, !isFlowMapping, let line = noteIDKeyLines.first else { return nil }
        let others = yamlLines.enumerated().contains { offset, text in
            yamlStartLine + offset != line && !text.trimmingCharacters(in: .whitespaces).isEmpty
        }
        return others ? line...line : location.lines
    }

    /// A UUID in its canonical form (`8-4-4-4-12` hexadecimal digits, either case), nothing around it.
    static func noteID(from text: String) -> UUID? {
        guard text.utf8.count == 36 else { return nil }
        return UUID(uuidString: text)
    }

    private var yamlLines: [Substring] {
        var lines = yaml.split(separator: "\n", omittingEmptySubsequences: false)
        if lines.last?.isEmpty == true { lines.removeLast() }
        return lines
    }

    private func keyLine(_ line: Int) -> Substring? {
        let lines = yamlLines
        let index = line - yamlStartLine
        return lines.indices.contains(index) ? lines[index] : nil
    }

    /// The top level is a flow mapping (`{…}`), on one line or several.
    private var isFlowMapping: Bool {
        yamlLines.first { Self.isEntryLine($0) }?.drop { $0 == " " || $0 == "\t" }.first == "{"
    }

    /// A line with content that is no comment: the first one starts the top level mapping.
    private static func isEntryLine(_ line: Substring) -> Bool {
        let content = line.drop { $0 == " " || $0 == "\t" }
        return !content.isEmpty && content.first != "#"
    }

    /// `note62-id:` at the very start of a line (plain or quoted key), followed by a space, a tab or the end.
    private static func startsNoteIDKey(_ line: Substring) -> Bool {
        for key in [noteIDKey, "\"\(noteIDKey)\"", "'\(noteIDKey)'"] where line.hasPrefix(key) {
            let rest = line.dropFirst(key.count).drop { $0 == " " || $0 == "\t" }
            guard rest.first == ":" else { continue }
            let after = rest.dropFirst()
            if after.isEmpty || after.first == " " || after.first == "\t" || after.first == "\r" { return true }
        }
        return false
    }
}

/// The stable ID of a note read from its text, and the text without the lines the app hides.
public enum NoteIdentity {
    /// The state of the ID in `text`.
    public static func state(in text: String) -> NoteIDState {
        guard mayHaveID(text) else { return .missing }
        return MarkdownDocument(text).frontmatter?.noteIDState ?? .missing
    }

    /// `text` without the hidden lines of a valid ID (``Frontmatter/hiddenNoteIDLines``), for counting words, characters
    /// and lines as the user sees them.
    public static func visibleText(_ text: String) -> String {
        guard mayHaveID(text), let hidden = MarkdownDocument(text).frontmatter?.hiddenNoteIDLines else { return text }
        return replacingLines(hidden, in: text, keepingLineBreaks: false)
    }

    /// `text` with the hidden lines of a valid ID left empty (their line breaks stay, so line numbers do not move), for
    /// the search: the ID is not found and not shown in a snippet.
    public static func blankingHiddenLines(_ text: String, frontmatter: Frontmatter?) -> String {
        guard let hidden = frontmatter?.hiddenNoteIDLines else { return text }
        return replacingLines(hidden, in: text, keepingLineBreaks: true)
    }

    /// Cheap test before the text is parsed: the key has to be somewhere in it.
    private static func mayHaveID(_ text: String) -> Bool { text.contains(Frontmatter.noteIDKey) }

    private static func replacingLines(_ lines: ClosedRange<Int>, in text: String, keepingLineBreaks: Bool) -> String {
        // By bytes, with the line breaks MarkdownKit counts: `\n`, `\r\n` and a lone `\r` (a `\r\n` is one `Character`).
        let bytes = Array(text.utf8)
        var result: [UInt8] = []
        result.reserveCapacity(bytes.count)
        var number = 0
        var start = 0
        while start < bytes.count {
            var breakStart = start
            while breakStart < bytes.count, bytes[breakStart] != 0x0A, bytes[breakStart] != 0x0D { breakStart += 1 }
            var end = breakStart
            if end < bytes.count {
                end += bytes[end] == 0x0D && end + 1 < bytes.count && bytes[end + 1] == 0x0A ? 2 : 1
            }
            if !lines.contains(number) {
                result += bytes[start..<end]
            } else if keepingLineBreaks {
                // The line break stays as the text has it, so line numbers do not move.
                result += bytes[breakStart..<end]
            }
            number += 1
            start = end
        }
        return String(bytes: result, encoding: .utf8) ?? text
    }
}
