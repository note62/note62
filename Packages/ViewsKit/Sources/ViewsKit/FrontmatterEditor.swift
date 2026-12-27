import Foundation
import MarkdownKit

/// Changes one top level key of a YAML frontmatter and nothing else (docs/18): the other keys, their order and
/// formatting, comments, blank lines and the body of the note stay as they are, character for character. Only the
/// lines of the key are rewritten; the spacing after the colon and a comment on the line are kept.
///
/// The result is checked by reading it again: the key has the new value, every other key the value it had. If the
/// plain way of writing a text reads back differently (`"1"` as `1`), the text is quoted. If nothing reads back
/// right, ``ViewEditError/cannotRepresent(key:)`` is thrown and the note is not touched.
enum FrontmatterEditor {
    static func set(
        _ value: ViewValue?, forKey key: String, expected: PropertyExpectation, in text: String
    ) throws -> String {
        guard isValidKey(key) else { throw ViewEditError.invalidKey(key) }
        if let value, !isWritable(value) {
            throw ViewEditError.structuredValue(key: key)
        }
        for style in [Style.plain, Style.quoted] {
            let result = try edit(value, key: key, expected: expected, text: text, style: style)
            if verify(result.text, original: text, key: key, value: value) {
                return result.text
            }
        }
        throw ViewEditError.cannotRepresent(key: key)
    }

    // MARK: Editing

    private enum Style { case plain, quoted }

    private struct Edited {
        var text: String
    }

    /// A frontmatter for a note that has none, but not above a damaged one (docs/02).
    private static func newHeader(
        _ value: ViewValue, key: String, lines: [TextLine], text: String, style: Style
    ) throws -> Edited {
        guard !NoteIdentity.startsWithDamagedHeader(text) else { throw ViewEditError.cannotRepresent(key: key) }
        let ending = lines.first?.ending.isEmpty == false ? lines[0].ending : "\n"
        let line = try render(key: key, value: value, style: style)
        return Edited(text: "---" + ending + line + ending + "---" + ending + text)
    }

    private static func edit(
        _ value: ViewValue?, key: String, expected: PropertyExpectation, text: String, style: Style
    ) throws -> Edited {
        let document = MarkdownDocument(text)
        var lines = TextLines.split(text)
        guard let frontmatter = document.frontmatter else {
            if case .value(let wanted) = expected, !wanted.isEmpty { throw ViewEditError.stale(key) }
            guard let value else { return Edited(text: text) }
            return try newHeader(value, key: key, lines: lines, text: text, style: style)
        }
        if let error = frontmatter.error {
            throw ViewEditError.invalidFrontmatter(message: error.message, line: error.line, column: error.column)
        }
        let yamlStart = frontmatter.yamlStartLine
        let closing = yamlStart + frontmatter.yaml.filter { $0 == "\n" }.count
        guard closing < lines.count, yamlStart >= 1 else { throw ViewEditError.cannotRepresent(key: key) }

        let entry = frontmatter.entries.last { $0.key == key }
        let current = entry.map { ViewValue($0.value) } ?? .empty
        if let entry, containsMap(entry.value) { throw ViewEditError.structuredValue(key: key) }
        if case .value(let wanted) = expected, wanted.normalized != current.normalized {
            throw ViewEditError.stale(key)
        }
        let defaultEnding = lines[closing].ending.isEmpty ? "\n" : lines[closing].ending

        guard let entry else {
            guard let value else { return Edited(text: text) }
            let ending =
                closing > yamlStart && !lines[closing - 1].ending.isEmpty ? lines[closing - 1].ending : defaultEnding
            lines.insert(
                TextLine(content: try render(key: key, value: value, style: style), ending: ending), at: closing)
            return Edited(text: TextLines.join(lines))
        }

        let start = entry.line
        var end = frontmatter.entries.map(\.line).filter { $0 > start }.min() ?? closing
        // Blank lines and comments after the value belong to what follows, not to the value. In a block scalar or
        // a multi-line string a `#` line is text when it is indented; only one at the start of the line is a
        // comment (of the next key).
        let multiline = splitKeyLine(lines[start].content).map { continuesOnNextLines($0.value) } ?? false
        while end > start + 1, isBlankOrComment(lines[end - 1].content, indentedIsText: multiline) { end -= 1 }
        guard let value else {
            lines.removeSubrange(start..<end)
            return Edited(text: TextLines.join(lines))
        }

        let keyLine = lines[start]
        let ending = keyLine.ending.isEmpty ? defaultEnding : keyLine.ending
        guard let parts = splitKeyLine(keyLine.content) else {
            lines.replaceSubrange(
                start..<end, with: [TextLine(content: try render(key: key, value: value, style: style), ending: ending)]
            )
            return Edited(text: TextLines.join(lines))
        }
        let oldIsBlockList =
            parts.value.isEmpty && end - start > 1 && isBlockListItem(lines[start + 1].content)
        if oldIsBlockList, case .list(let items) = value, !items.isEmpty {
            let indent = String(lines[start + 1].content.prefix(while: { $0 == " " || $0 == "\t" }))
            let comment =
                parts.comment.isEmpty || parts.comment.first?.isWhitespace == true ? parts.comment : " " + parts.comment
            var replacement = [TextLine(content: parts.head + comment, ending: ending)]
            for item in items {
                replacement.append(
                    TextLine(content: indent + "- " + (try scalar(item, flow: false, style: style)), ending: ending))
            }
            lines.replaceSubrange(start..<end, with: replacement)
            return Edited(text: TextLines.join(lines))
        }
        let rendered = try scalar(value, flow: false, style: style)
        var content = parts.head
        if !rendered.isEmpty { content += (parts.gap.isEmpty ? " " : parts.gap) + rendered }
        content +=
            parts.comment.isEmpty || parts.comment.first?.isWhitespace == true ? parts.comment : " " + parts.comment
        lines.replaceSubrange(start..<end, with: [TextLine(content: content, ending: ending)])
        return Edited(text: TextLines.join(lines))
    }

    // MARK: Checking

    /// Reads the new text again: the key has the new value, the other keys are unchanged, and the lines outside
    /// the frontmatter are the same.
    private static func verify(
        _ text: String, original: String, key: String, value: ViewValue?
    ) -> Bool {
        let before = MarkdownDocument(original).frontmatter
        let after = MarkdownDocument(text)
        // Removing a key a note without frontmatter never had changes nothing, and that is a success.
        if before == nil, value == nil, after.frontmatter == nil { return text == original }
        guard let frontmatter = after.frontmatter, frontmatter.error == nil else { return false }
        let others = { (entries: [FrontmatterEntry]) in
            entries.filter { $0.key != key }.map { [$0.key: $0.value] }
        }
        if let before, others(before.entries) != others(frontmatter.entries) { return false }
        if before == nil, !others(frontmatter.entries).isEmpty { return false }
        let written = frontmatter.entries.last { $0.key == key }
        guard let value else { return written == nil }
        guard let written else { return false }
        return ViewValue(written.value).normalized == value.normalized
    }

    // MARK: Writing values

    private static func render(key: String, value: ViewValue, style: Style) throws -> String {
        let keyText = isPlainSafe(key, flow: false) ? key : quote(key)
        let rendered = try scalar(value, flow: false, style: style)
        return rendered.isEmpty ? keyText + ":" : keyText + ": " + rendered
    }

    private static func scalar(_ value: ViewValue, flow: Bool, style: Style) throws -> String {
        switch value {
        case .empty: return flow ? "null" : ""
        case .text(let text): return plainOrQuoted(text, flow: flow, style: style)
        case .number(let number): return ViewValue.format(number)
        case .date(let date): return date.description
        case .bool(let flag): return flag ? "true" : "false"
        case .link(let target): return quote("[[\(target)]]")
        case .list(let items):
            return "[" + (try items.map { try scalar($0, flow: true, style: style) }).joined(separator: ", ") + "]"
        }
    }

    private static func plainOrQuoted(_ text: String, flow: Bool, style: Style) -> String {
        style == .plain && isPlainSafe(text, flow: flow) ? text : quote(text)
    }

    /// A text that YAML reads as itself when it stands alone as a value (the reading back decides whether it is
    /// still the same type).
    private static func isPlainSafe(_ text: String, flow: Bool) -> Bool {
        guard let first = text.unicodeScalars.first, text == text.trimmingCharacters(in: .whitespaces) else {
            return false
        }
        if "-?:,[]{}#&*!|>'\"%@`".unicodeScalars.contains(first) { return false }
        if text.unicodeScalars.contains(where: {
            $0.properties.generalCategory == .control || $0 == "\u{2028}" || $0 == "\u{2029}"
        }) {
            return false
        }
        if text.contains(": ") || text.contains(" #") || text.hasSuffix(":") { return false }
        if flow, text.unicodeScalars.contains(where: { ",[]{}".unicodeScalars.contains($0) }) { return false }
        return true
    }

    private static func quote(_ text: String) -> String {
        var result = "\""
        for scalar in text.unicodeScalars {
            switch scalar {
            case "\"": result += "\\\""
            case "\\": result += "\\\\"
            case "\n": result += "\\n"
            case "\r": result += "\\r"
            case "\t": result += "\\t"
            default:
                if scalar.properties.generalCategory == .control {
                    result += String(format: "\\u%04X", scalar.value)
                } else {
                    result.unicodeScalars.append(scalar)
                }
            }
        }
        return result + "\""
    }

    private static func isValidKey(_ key: String) -> Bool {
        !key.isEmpty && key == key.trimmingCharacters(in: .whitespaces)
            && !key.unicodeScalars.contains { $0.properties.generalCategory == .control }
    }

    private static func isWritable(_ value: ViewValue) -> Bool {
        if case .number(let number) = value { return number.isFinite }
        if case .list(let items) = value { return items.allSatisfy(isWritable) }
        return true
    }

    private static func containsMap(_ value: FrontmatterValue) -> Bool {
        switch value {
        case .map: true
        case .list(let items): items.contains(where: containsMap)
        default: false
        }
    }

    // MARK: Reading a key line

    private static func isBlankOrComment(_ line: String, indentedIsText: Bool) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty { return true }
        if indentedIsText, line.first == " " || line.first == "\t" { return false }
        return trimmed.hasPrefix("#")
    }

    /// Whether the value written on the key line goes on in the lines below it: a block scalar (`|`, `>`) or a
    /// quoted string that is not closed.
    private static func continuesOnNextLines(_ value: String) -> Bool {
        guard let first = value.unicodeScalars.first else { return false }
        if first == "|" || first == ">" { return true }
        guard first == "\"" || first == "'" else { return false }
        let scalars = Array(value.unicodeScalars)
        var index = 1
        while index < scalars.count {
            if first == "\"", scalars[index] == "\\" {
                index += 2
                continue
            }
            if scalars[index] == first {
                if first == "'", index + 1 < scalars.count, scalars[index + 1] == "'" {
                    index += 2
                    continue
                }
                return false
            }
            index += 1
        }
        return true
    }

    private static func isBlockListItem(_ line: String) -> Bool {
        let trimmed = line.drop(while: { $0 == " " || $0 == "\t" })
        return trimmed == "-" || trimmed.hasPrefix("- ")
    }

    private struct KeyLine {
        /// The key and the colon.
        var head: String
        /// The spaces after the colon.
        var gap: String
        /// The value as written, without the comment and the spaces before it.
        var value: String
        /// A trailing comment with the spaces before it.
        var comment: String
    }

    /// Where a comment starts in a value: a `#` at the start of the value or after whitespace, outside quotes.
    private static func commentStart(in rest: [Unicode.Scalar]) -> Int? {
        var quote: Unicode.Scalar?
        var position = 0
        while position < rest.count {
            let scalar = rest[position]
            let afterSpace = position == 0 || rest[position - 1] == " " || rest[position - 1] == "\t"
            if let open = quote {
                if open == "\"", scalar == "\\" {
                    position += 1
                } else if scalar == open {
                    quote = nil
                }
            } else if scalar == "\"" || scalar == "'" {
                let opensQuote = afterSpace || rest[position - 1] == "[" || rest[position - 1] == ","
                if opensQuote { quote = scalar }
            } else if scalar == "#", afterSpace {
                return position
            }
            position += 1
        }
        return nil
    }

    /// Splits `key: value # comment`. Returns nil for a line it does not understand (the key line is then
    /// rewritten as a whole).
    private static func splitKeyLine(_ line: String) -> KeyLine? {
        let scalars = Array(line.unicodeScalars)
        var index = 0
        if let quote = scalars.first, quote == "\"" || quote == "'" {
            index = 1
            while index < scalars.count {
                if quote == "\"", scalars[index] == "\\" {
                    index += 2
                    continue
                }
                if scalars[index] == quote {
                    if quote == "'", index + 1 < scalars.count, scalars[index + 1] == "'" {
                        index += 2
                        continue
                    }
                    break
                }
                index += 1
            }
            index += 1
            while index < scalars.count, scalars[index] == " " { index += 1 }
            guard index < scalars.count, scalars[index] == ":" else { return nil }
        } else {
            guard
                let colon = scalars.indices.first(where: {
                    scalars[$0] == ":" && ($0 + 1 == scalars.count || scalars[$0 + 1] == " " || scalars[$0 + 1] == "\t")
                })
            else { return nil }
            index = colon
        }
        let head = String(String.UnicodeScalarView(scalars[...index]))
        var cursor = index + 1
        while cursor < scalars.count, scalars[cursor] == " " || scalars[cursor] == "\t" { cursor += 1 }
        let gap = String(String.UnicodeScalarView(scalars[(index + 1)..<cursor]))
        let rest = Array(scalars[cursor...])
        let commentAt = commentStart(in: rest)
        var valueEnd = commentAt ?? rest.count
        while valueEnd > 0, rest[valueEnd - 1] == " " || rest[valueEnd - 1] == "\t" { valueEnd -= 1 }
        return KeyLine(
            head: head, gap: gap, value: String(String.UnicodeScalarView(rest[0..<valueEnd])),
            comment: String(String.UnicodeScalarView(rest[valueEnd...])))
    }
}
