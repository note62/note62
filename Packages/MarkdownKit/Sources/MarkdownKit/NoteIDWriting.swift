import Foundation

extension NoteIdentity {
    /// `text` with `id` as its stable ID (docs/02, "Stable note ID"), changed as little as possible:
    ///
    /// - no frontmatter: one with only the ID goes before the text (after a BOM),
    /// - a frontmatter without the key: the key line goes first in it,
    /// - a key that is not valid or is another ID: every top level key line (with the lines of its value) goes, and
    ///   one key line takes the place of the first,
    /// - an ID in a flow mapping (`{note62-id: …}`): the value is replaced in its line.
    ///
    /// New lines take the line break of the opening line (else `\n`). Returns `text` when it already has `id`, and nil
    /// when the result would not be read as `id` (YAML that cannot be read, a flow mapping without the key): such a
    /// note is left as it is.
    public static func settingID(_ id: UUID, in text: String) -> String? {
        let value = id.uuidString.lowercased()
        guard let frontmatter = MarkdownDocument(text).frontmatter else {
            return verified(prependingFrontmatter(value, to: text), id)
        }
        let state = frontmatter.noteIDState
        if case .valid(id) = state { return text }
        var lines = TextLines(text)
        let indent = String(repeating: " ", count: frontmatter.rootIndent)
        let keyLines = frontmatter.noteIDKeyLines
        if keyLines.isEmpty, case .valid = state {
            // A flow mapping: the ID shares its line with other properties.
            guard let entry = frontmatter.entries.last(where: { $0.key == Frontmatter.noteIDKey }),
                case .string(let old) = entry.value, lines.contents.indices.contains(entry.line),
                let range = lines.contents[entry.line].range(of: old)
            else { return nil }
            lines.contents[entry.line].replaceSubrange(range, with: value)
        } else if keyLines.isEmpty {
            lines.insert(indent + "\(Frontmatter.noteIDKey): " + value, at: frontmatter.yamlStartLine)
        } else {
            let closing = frontmatter.location.lines.upperBound
            var removed = Set<Int>()
            for key in keyLines {
                removed.insert(key)
                var next = key + 1
                while next < closing, let end = valueEnd(from: next, before: closing, in: lines, indent: indent.count) {
                    removed.formUnion(next...end)
                    next = end + 1
                }
            }
            lines.remove(removed, puttingAt: keyLines[0], indent + "\(Frontmatter.noteIDKey): " + value)
        }
        return verified(lines.joined, id)
    }

    /// The last line of the value that continues at `line` (deeper lines, a sequence at the same indentation, blank
    /// lines before one of those), nil when `line` starts the next top level entry.
    private static func valueEnd(from line: Int, before closing: Int, in lines: TextLines, indent: Int) -> Int? {
        var current = line
        while current < closing, lines.contents[current].allSatisfy({ $0 == " " || $0 == "\t" }) { current += 1 }
        guard current < closing else { return nil }
        let content = lines.contents[current]
        let depth = content.prefix { $0 == " " }.count
        let rest = content.dropFirst(depth)
        let isValue = depth > indent || (depth == indent && (rest == "-" || rest.hasPrefix("- ")))
        return isValue ? current : nil
    }

    private static func prependingFrontmatter(_ value: String, to text: String) -> String {
        let bom = text.hasPrefix("\u{FEFF}") ? "\u{FEFF}" : ""
        let body = text.dropFirst(bom.count)
        let lineBreak = TextLines(text).breaks.first { !$0.isEmpty } ?? "\n"
        return bom + "---" + lineBreak + "\(Frontmatter.noteIDKey): " + value + lineBreak + "---" + lineBreak + body
    }

    private static func verified(_ text: String, _ id: UUID) -> String? {
        guard case .valid(let read) = state(in: text), read == id else { return nil }
        return text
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

    /// Removes `lines` and puts `line` where `position` was.
    mutating func remove(_ lines: Set<Int>, puttingAt position: Int, _ line: String) {
        var newContents: [String] = []
        var newBreaks: [String] = []
        for index in contents.indices {
            if index == position {
                newContents.append(line)
                newBreaks.append(breaks[index].isEmpty ? lineBreak : breaks[index])
            }
            guard !lines.contains(index) else { continue }
            newContents.append(contents[index])
            newBreaks.append(breaks[index])
        }
        contents = newContents
        breaks = newBreaks
    }

    var joined: String { zip(contents, breaks).map { $0 + $1 }.joined() }
}
