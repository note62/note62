import Foundation
import MarkdownKit

/// Adds tags to the `tags` field of the front matter of a note (docs/02) and changes nothing else: the other fields,
/// their order, comments and the body stay as they are. The result is read again, and it is used only when it has
/// exactly the old tags plus the new ones; otherwise nothing is proposed (`QuickActionError.frontmatterNotEditable`).
enum NoteTagEditor {
    static func adding(_ tags: [String], to text: String) throws -> String {
        guard !tags.isEmpty else { return text }
        let document = MarkdownDocument(text)
        let before = document.frontmatter?.tags ?? []
        if document.frontmatter?.error != nil { throw QuickActionError.frontmatterNotEditable }
        var lines = splitLines(text)
        let result: [String]
        if let frontmatter = document.frontmatter {
            guard let edited = edit(lines, frontmatter: frontmatter, adding: tags) else {
                throw QuickActionError.frontmatterNotEditable
            }
            result = edited
        } else {
            let ending = lines.first.map(lineEnding) ?? "\n"
            let bom = lines.first?.hasPrefix("\u{FEFF}") == true
            if bom { lines[0].removeFirst() }
            result =
                [
                    (bom ? "\u{FEFF}" : "") + "---" + ending, "tags: [" + tags.joined(separator: ", ") + "]" + ending,
                    "---" + ending,
                ]
                + lines
        }
        let joined = result.joined()
        // The check: the tags read back are the old ones and the new ones, and no other field changed.
        let after = MarkdownDocument(joined).frontmatter
        guard let after, after.error == nil, after.tags == before + tags,
            otherFields(after) == otherFields(document.frontmatter)
        else { throw QuickActionError.frontmatterNotEditable }
        return joined
    }

    // MARK: Editing

    private static func edit(_ lines: [String], frontmatter: Frontmatter, adding tags: [String]) -> [String]? {
        let first = frontmatter.yamlStartLine
        let closing = first + frontmatter.yaml.filter { $0 == "\n" }.count
        guard first >= 1, closing < lines.count else { return nil }
        let ending = lineEnding(lines[first - 1])
        var lines = lines
        guard let entry = frontmatter.entries.last(where: { $0.key == "tags" }) else {
            lines.insert("tags: [" + tags.joined(separator: ", ") + "]" + ending, at: closing)
            return lines
        }
        let start = entry.line
        let next = frontmatter.entries.map(\.line).filter { $0 > start }.min() ?? closing
        guard start >= first, start < closing else { return nil }
        let content = stripEnding(lines[start])
        let value = String(content.dropFirst("tags:".count)).trimmingCharacters(in: .whitespaces)
        guard content.hasPrefix("tags:"), !value.contains("#") else { return nil }
        if value.hasPrefix("["), value.hasSuffix("]"), next == start + 1 {
            // A list on one line: `tags: [a, b]` or `tags: []`.
            let inner = value.dropFirst().dropLast().trimmingCharacters(in: .whitespaces)
            let items = (inner.isEmpty ? [] : [inner]) + tags
            lines[start] = "tags: [" + items.joined(separator: ", ") + "]" + ending
            return lines
        }
        if value.isEmpty {
            // A list of lines: `tags:` followed by `- a` lines (or by nothing).
            var last = start
            var indent = "  "
            var index = start + 1
            while index < next {
                let item = stripEnding(lines[index])
                let trimmed = item.trimmingCharacters(in: .whitespaces)
                if trimmed.hasPrefix("- ") || trimmed == "-" {
                    last = index
                    indent = String(item.prefix { $0 == " " || $0 == "\t" })
                } else if !trimmed.isEmpty {
                    return nil
                }
                index += 1
            }
            lines.insert(contentsOf: tags.map { indent + "- " + $0 + ending }, at: last + 1)
            return lines
        }
        // A text such as `tags: a, b`, a list over several lines or a value with a comment: left as it is.
        return nil
    }

    private struct Field: Hashable {
        var key: String
        var value: FrontmatterValue
    }

    private static func otherFields(_ frontmatter: Frontmatter?) -> [Field] {
        (frontmatter?.entries ?? []).filter { $0.key != "tags" }.map { Field(key: $0.key, value: $0.value) }
    }

    // MARK: Lines

    /// The lines with their terminators (`"\n"`, `"\r\n"` or `"\r"`), so that joining them gives the text back.
    private static func splitLines(_ text: String) -> [String] {
        var lines: [String] = []
        var current = String.UnicodeScalarView()
        var iterator = text.unicodeScalars.makeIterator()
        var pending = iterator.next()
        while let scalar = pending {
            pending = iterator.next()
            current.append(scalar)
            if scalar == "\n" || (scalar == "\r" && pending != "\n") {
                lines.append(String(current))
                current = String.UnicodeScalarView()
            }
        }
        if !current.isEmpty { lines.append(String(current)) }
        return lines
    }

    private static func lineEnding(_ line: String) -> String {
        if line.hasSuffix("\r\n") { return "\r\n" }
        if line.hasSuffix("\r") { return "\r" }
        return "\n"
    }

    private static func stripEnding(_ line: String) -> String {
        var line = line
        while line.last == "\n" || line.last == "\r" || line.last == "\r\n" { line.removeLast() }
        return line
    }
}
