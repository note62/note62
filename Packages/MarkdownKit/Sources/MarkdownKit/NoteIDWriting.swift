import Foundation

extension NoteIdentity {
    /// `text` with `id` as its stable ID (docs/02, "Stable note ID"), changed as little as possible:
    ///
    /// - no frontmatter: one with only the ID goes before the text (after a BOM),
    /// - a frontmatter without the key: the key line goes first in it,
    /// - an empty key (`id:`, `id: ""`, `id: null`): its line takes the ID.
    ///
    /// An ID the note has stays (the text is returned as it is), unless `replacing` (a new note made from a template
    /// or a copy is another note): its value is replaced in its line. New lines take the line break of the opening line
    /// (else `\n`). Returns nil when the note cannot take the ID: a value of the key that cannot be read (the app never
    /// rewrites it), YAML that cannot be read, an empty key in a flow mapping, or a damaged header
    /// (``startsWithDamagedHeader(_:)``).
    public static func settingID(_ id: String, in text: String, replacing: Bool = false) -> String? {
        // A second header above a damaged one would repeat at every save (#1378).
        guard !startsWithDamagedHeader(text) else { return nil }
        for value in [id, quoted(id)] {
            guard let written = writing(value, in: text, replacing: replacing) else { return nil }
            if written == text { return text }
            if case .valid(id) = state(in: written) { return written }
        }
        return nil
    }

    /// `text` with `value` (the ID as YAML) written, nil when it cannot be.
    private static func writing(_ value: String, in text: String, replacing: Bool) -> String? {
        guard let frontmatter = MarkdownDocument(text).frontmatter else {
            return prependingFrontmatter(value, to: text)
        }
        var lines = TextLines(text)
        let indent = String(repeating: " ", count: frontmatter.rootIndent)
        let keyLines = frontmatter.noteIDKeyLines
        switch frontmatter.noteIDState {
        case .unreadable: return nil
        case .valid:
            guard replacing else { return text }
            if frontmatter.isFlowMapping {
                // A flow mapping: the ID may share its line with other properties.
                guard let found = frontmatter.flowNoteIDValue, lines.contents.indices.contains(found.line) else {
                    return nil
                }
                let utf16 = lines.contents[found.line].utf16
                guard let start = utf16.index(utf16.startIndex, offsetBy: found.offset, limitedBy: utf16.endIndex),
                    let end = utf16.index(start, offsetBy: found.length, limitedBy: utf16.endIndex)
                else { return nil }
                lines.contents[found.line].replaceSubrange(start..<end, with: value)
            } else {
                lines.contents[keyLines[0]] = indent + "\(Frontmatter.noteIDKey): " + value
            }
        case .missing:
            // An empty key in a flow mapping is not filled: its line may hold other properties.
            if frontmatter.isFlowMapping, !keyLines.isEmpty { return nil }
            if let line = keyLines.first {
                lines.contents[line] = indent + "\(Frontmatter.noteIDKey): " + value
            } else if frontmatter.entries.contains(where: { $0.key == Frontmatter.noteIDKey }) {
                return nil
            } else {
                lines.insert(indent + "\(Frontmatter.noteIDKey): " + value, at: frontmatter.yamlStartLine)
            }
        }
        return lines.joined
    }

    /// `id` in double quotes, for an ID that YAML would not read as the same text without them (`null`, `a: b`).
    private static func quoted(_ id: String) -> String {
        "\"" + id.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }

    private static func prependingFrontmatter(_ value: String, to text: String) -> String {
        let bom = text.hasPrefix("\u{FEFF}") ? "\u{FEFF}" : ""
        let body = text.dropFirst(bom.count)
        let lineBreak = TextLines(text).breaks.first { !$0.isEmpty } ?? "\n"
        return bom + "---" + lineBreak + "\(Frontmatter.noteIDKey): " + value + lineBreak + "---" + lineBreak + body
    }
}

/// The lines of a text with their breaks (`\n`, `\r\n` or a lone `\r`, as MarkdownKit counts lines).
private struct TextLines {
    var contents: [String] = []
    var breaks: [String] = []

    init(_ text: String) {
        var current = ""
        for character in text {
            if character == "\n" || character == "\r\n" || character == "\r" {
                contents.append(current)
                breaks.append(String(character))
                current = ""
            } else {
                current.append(character)
            }
        }
        contents.append(current)
        breaks.append("")
    }

    /// The break of the opening line, for lines that are added.
    private var lineBreak: String { breaks.first { !$0.isEmpty } ?? "\n" }

    mutating func insert(_ line: String, at index: Int) {
        contents.insert(line, at: index)
        breaks.insert(lineBreak, at: index)
    }

    var joined: String { zip(contents, breaks).map { $0 + $1 }.joined() }
}
