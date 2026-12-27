import Foundation

/// What a note says about its stable ID (docs/02, "Stabilní ID poznámky"): the `id` key of the frontmatter.
public enum NoteIDState: Sendable, Hashable {
    /// No `id` key (or no frontmatter at all), or one with an empty value (`id:`, `id: ""`, `id: null`).
    case missing
    /// One `id` key with a value of one line: the ID is its text, whatever it is (a UUID, a number, a word).
    case valid(String)
    /// The key is there, but its value is not one line of text (a list, a map, text over several lines), it is
    /// repeated, or the YAML cannot be read. The note has no ID, and the app leaves the value as it is: it never
    /// rewrites or removes what the key holds.
    case unreadable
}

extension Frontmatter {
    /// The key of the stable ID of a note.
    public static let noteIDKey = "id"

    /// The state of the stable ID. The key lines are read from the text, so a repeated key (which makes the YAML
    /// invalid) is found as well; a key that does not start a line (a flow mapping, `{id: …}`) is read from the parsed
    /// entries.
    public var noteIDState: NoteIDState {
        let lines = noteIDKeyLines
        let parsed = error == nil ? entries.last(where: { $0.key == Self.noteIDKey }) : nil
        guard !lines.isEmpty || parsed != nil else { return .missing }
        guard error == nil, lines.count <= 1, let entry = parsed else { return .unreadable }
        if case .null = entry.value { return .missing }
        guard entry.scalarStyle != .block, let text = entry.value.scalarText else { return .unreadable }
        if text.trimmingCharacters(in: .whitespaces).isEmpty { return .missing }
        guard !text.contains(where: \.isNewline) else { return .unreadable }
        if isFlowMapping {
            // A flow mapping: the value of the key has to be whole in one line.
            guard let written = flowNoteIDValue?.text else { return .unreadable }
            guard case .string = entry.value else { return .valid(written) }
            // A plain string is the text as written; a quoted one closes in the line (the scan found its end).
            if let quote = written.first, quote == "\"" || quote == "'" { return .valid(text) }
            return written == text ? .valid(text) : .unreadable
        }
        guard let keyLine = lines.first, let line = self.keyLine(keyLine), !continues(after: keyLine) else {
            return .unreadable
        }
        // A quoted value has to close on the key line: one folded from more lines is no ID of one line.
        let value = Self.valueText(of: line)
        let quoted = value.first == "\"" || value.first == "'"
        if quoted, Self.afterQuoted(value, from: value.startIndex) == nil { return .unreadable }
        // A number, a date or a boolean is the ID as written: `007` is not `7`.
        if case .string = entry.value { return .valid(text) }
        let written = Self.plainValue(of: line)
        return written.isEmpty ? .unreadable : .valid(written)
    }

    /// Where the value of the `id` key of a flow mapping is written: its line (in the note), and its place in the line
    /// (UTF-16 offset and length) with its text. The mapping is scanned from its opening brace, so nested values over
    /// several lines are skipped; nil when the key is not found or its value is not whole in one line.
    var flowNoteIDValue: FlowNoteIDValue? {
        let lines = yamlLines
        guard let first = lines.firstIndex(where: Self.isEntryLine) else { return nil }
        let text = lines[first...].joined(separator: "\n")
        guard let range = Self.flowValueRange(in: text) else { return nil }
        let value = text[range]
        guard !value.contains(where: \.isNewline) else { return nil }
        let before = text[..<range.lowerBound]
        let lineOffset = before.reduce(0) { $1.isNewline ? $0 + 1 : $0 }
        let lineStart = before.lastIndex(where: \.isNewline).map { text.index(after: $0) } ?? text.startIndex
        return FlowNoteIDValue(
            line: yamlStartLine + first + lineOffset,
            offset: text.utf16.distance(from: lineStart, to: range.lowerBound),
            length: value.utf16.count, text: String(value))
    }

    /// The value of the `id` key in a flow mapping: its line in the note, its UTF-16 offset and length in the line.
    struct FlowNoteIDValue {
        let line: Int
        let offset: Int
        let length: Int
        let text: String
    }

    /// Where the value of the top level `id` key is in the text of a flow mapping that starts with its opening brace:
    /// from after the colon to the next `,` or `}` of the mapping, quoted scalars, comments and nested values skipped. Nil when
    /// there is no such key or the text cannot be scanned (a quote that does not close).
    private static func flowValueRange(in text: String) -> Range<String.Index>? {
        var depth = 0
        var expectsKey = false
        // A quote opens a quoted scalar only where a scalar starts: `John's notes` is plain text.
        var scalarStarts = true
        var found: Range<String.Index>?
        var valueStart: String.Index?
        // The end of the last text that is no blank and no comment: where a value ends.
        var contentEnd = text.startIndex
        var index = text.startIndex
        while index < text.endIndex {
            let character = text[index]
            if isBlank(character) {
                index = text.index(after: index)
                continue
            }
            // A `#` at the start or after a blank starts a comment up to the end of the line; `a#b` is plain text.
            if character == "#", index == text.startIndex || isBlank(text[text.index(before: index)]) {
                index = text[index...].firstIndex(where: \.isNewline) ?? text.endIndex
                continue
            }
            if expectsKey, depth == 1 {
                expectsKey = false
                if let start = keyValueStart(in: text, at: index) {
                    (valueStart, scalarStarts, index) = (start, true, start)
                    continue
                }
            }
            if (character == "\"" || character == "'") && scalarStarts {
                guard let end = afterQuoted(text, from: index) else { return nil }
                (index, contentEnd, scalarStarts) = (end, end, false)
                continue
            }
            scalarStarts = "{[}],:".contains(character)
            switch character {
            case "{", "[":
                depth += 1
                if depth == 1 { expectsKey = true }
            case "}", "]", ",":
                if depth == 1, let start = valueStart {
                    found = start..<max(start, contentEnd)
                    valueStart = nil
                }
                if character != "," { depth -= 1 } else if depth == 1 { expectsKey = true }
            default: break
            }
            index = text.index(after: index)
            contentEnd = index
        }
        guard valueStart == nil, let found, !found.isEmpty else { return nil }
        return found
    }

    private static func isBlank(_ character: Character) -> Bool {
        character == " " || character == "\t" || character.isNewline
    }

    /// The index after the quoted scalar that opens at `index` (`\"` escapes in double quotes, `''` is an apostrophe
    /// in single ones); nil when it does not close in `text`.
    private static func afterQuoted<Text: StringProtocol>(_ text: Text, from index: Text.Index) -> Text.Index? {
        let quote = text[index]
        var index = text.index(after: index)
        while index < text.endIndex {
            let character = text[index]
            let next = text.index(after: index)
            if quote == "\"", character == "\\" {
                index = next < text.endIndex ? text.index(after: next) : next
            } else if character == quote, quote == "'", next < text.endIndex, text[next] == "'" {
                index = text.index(after: next)
            } else if character == quote {
                return next
            } else {
                index = next
            }
        }
        return nil
    }

    /// Where the value starts when a key `id` (plain or quoted) begins at `index`: after its colon and the spaces.
    private static func keyValueStart(in line: String, at index: String.Index) -> String.Index? {
        let rest = line[index...]
        for key in [noteIDKey, "\"\(noteIDKey)\"", "'\(noteIDKey)'"] where rest.hasPrefix(key) {
            let afterKey = rest.dropFirst(key.count).drop { $0 == " " || $0 == "\t" }
            guard afterKey.first == ":" else { continue }
            let afterColon = afterKey.dropFirst()
            // After a quoted key the value may follow the colon at once (`{"id":"a"}`), after a plain one not.
            let quotedKey = key != noteIDKey
            guard quotedKey || afterColon.first.map({ $0 == " " || $0 == "\t" || $0 == "," || $0 == "}" }) ?? true
            else { continue }
            return afterColon.drop { $0 == " " || $0 == "\t" }.startIndex
        }
        return nil
    }

    /// Whether the value that starts on `line` goes on in the next one (a deeper line that is no comment).
    private func continues(after line: Int) -> Bool {
        guard let next = keyLine(line + 1) else { return false }
        let content = next.drop { $0 == " " || $0 == "\t" }
        guard !content.isEmpty, content.first != "#" else { return false }
        return next.prefix { $0 == " " }.count > rootIndent
    }

    /// The text after the first `:` of a `key: value` line, without the spaces before it (the key has no colon).
    private static func valueText(of line: Substring) -> Substring {
        guard let colon = line.firstIndex(of: ":") else { return "" }
        return line[line.index(after: colon)...].drop { $0 == " " || $0 == "\t" }
    }

    /// The value of a `key: value` line without quotes, as written: the text after the first `:` without a comment.
    private static func plainValue(of line: Substring) -> String {
        guard let colon = line.firstIndex(of: ":") else { return "" }
        var value = line[line.index(after: colon)...]
        if let comment = value.range(of: " #") ?? value.range(of: "\t#") { value = value[..<comment.lowerBound] }
        return value.trimmingCharacters(in: .whitespaces)
    }

    /// The stable ID when the note has one.
    public var noteID: String? {
        if case .valid(let id) = noteIDState { return id }
        return nil
    }

    /// The lines (0-based, in the note) on which a top level `id` key starts, in the order of the text.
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

    /// The lines the app does not count (words, search): the line of the ID, or the whole frontmatter when the ID is
    /// everything in it. Nil when nothing is hidden (no ID, or a value that cannot be read: the user sees it; or one in
    /// a flow mapping, which may share its line with other properties).
    public var hiddenNoteIDLines: ClosedRange<Int>? {
        guard case .valid = noteIDState, !isFlowMapping, let line = noteIDKeyLines.first else { return nil }
        let others = yamlLines.enumerated().contains { offset, text in
            yamlStartLine + offset != line && !text.trimmingCharacters(in: .whitespaces).isEmpty
        }
        return others ? line...line : location.lines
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
    var isFlowMapping: Bool {
        yamlLines.first { Self.isEntryLine($0) }?.drop { $0 == " " || $0 == "\t" }.first == "{"
    }

    /// A line with content that is no comment: the first one starts the top level mapping.
    private static func isEntryLine(_ line: Substring) -> Bool {
        let content = line.drop { $0 == " " || $0 == "\t" }
        return !content.isEmpty && content.first != "#"
    }

    /// `id:` at the very start of a line (plain or quoted key), followed by a space, a tab or the end.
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

    /// Whether `text` opens with a header that has an `id:` key and is damaged (docs/02): a `---` line is gone, or
    /// was turned into other dashes (#1378). It is no frontmatter any more, so the note looks as if it had no ID; a
    /// second header must not be put above it. False whenever the text has a frontmatter.
    public static func startsWithDamagedHeader(_ text: String) -> Bool {
        let start = text.hasPrefix("\u{FEFF}") ? text.dropFirst() : text[...]
        // A header is short; the rest of a large note is not looked at.
        let lines = start.prefix(4096).split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
        guard let opening = lines.first, hasDamagedFences(lines) || lostAFence(lines, opening: opening) else {
            return false
        }
        // A header that ends with `...` is whole; a dash later in its body says nothing.
        return MarkdownDocument(text).frontmatter == nil
    }

    /// Both lines are there and at least one of them is not `---`.
    private static func hasDamagedFences(_ lines: [Substring]) -> Bool {
        guard let opening = lines.first, isDashLine(opening),
            let closing = lines.dropFirst().firstIndex(where: isDashLine),
            !(isRule(opening) && isRule(lines[closing]))
        else { return false }
        return lines[1..<closing].contains(where: startsIDLine)
    }

    /// The opening line is followed by the lines of a header with an ID, or such lines open the text and a line of
    /// dashes ends them.
    private static func lostAFence(_ lines: [Substring], opening: Substring) -> Bool {
        if isDashLine(opening) {
            return lines.dropFirst().prefix(while: isHeaderLine).contains(where: startsIDLine)
        }
        guard isKeyLine(opening) else { return false }
        let header = lines.prefix(while: isHeaderLine)
        return header.contains(where: startsIDLine) && header.endIndex < lines.count
            && isDashLine(lines[header.endIndex])
    }

    private static func startsIDLine(_ line: Substring) -> Bool {
        line.hasPrefix("\(Frontmatter.noteIDKey):")
    }

    /// A key, a list item, a comment or an indented line.
    private static func isHeaderLine(_ line: Substring) -> Bool {
        guard let first = line.first, !line.allSatisfy(\.isWhitespace) else { return false }
        return first == " " || first == "\t" || first == "#" || line.hasPrefix("- ") || isKeyLine(line)
    }

    private static func isKeyLine(_ line: Substring) -> Bool {
        guard let first = line.first, !first.isWhitespace, first != "#", first != "-",
            let colon = line.firstIndex(of: ":")
        else { return false }
        let after = line[line.index(after: colon)...].first
        return colon != line.startIndex && (after == nil || after == " " || after == "\t")
    }

    private static func isRule(_ line: Substring) -> Bool { trimmingEnd(line) == "---" }

    /// `---`, or what a keyboard makes of it: en and em dashes, with hyphens left beside them.
    private static func isDashLine(_ line: Substring) -> Bool {
        let dashes = trimmingEnd(line)
        return dashes == "---"
            || (dashes.allSatisfy { "-\u{2013}\u{2014}".contains($0) }
                && dashes.contains { $0 == "\u{2013}" || $0 == "\u{2014}" })
    }

    private static func trimmingEnd(_ line: Substring) -> Substring {
        var end = line
        while end.last == " " || end.last == "\t" { end.removeLast() }
        return end
    }

    /// `text` without the hidden lines of the ID (``Frontmatter/hiddenNoteIDLines``), for counting words, characters
    /// and lines as the user sees them.
    public static func visibleText(_ text: String) -> String {
        guard mayHaveID(text), let hidden = MarkdownDocument(text).frontmatter?.hiddenNoteIDLines else { return text }
        return replacingLines(hidden, in: text, keepingLineBreaks: false)
    }

    /// `text` with the hidden lines of the ID left empty (their line breaks stay, so line numbers do not move), for
    /// the search: the ID is not found and not shown in a snippet.
    public static func blankingHiddenLines(_ text: String, frontmatter: Frontmatter?) -> String {
        guard let hidden = frontmatter?.hiddenNoteIDLines else { return text }
        return replacingLines(hidden, in: text, keepingLineBreaks: true)
    }

    /// Cheap test before the text is parsed: a frontmatter opens the text, and the key is somewhere in it.
    private static func mayHaveID(_ text: String) -> Bool {
        let start = text.hasPrefix("\u{FEFF}") ? text.dropFirst() : text[...]
        return start.hasPrefix("---") && text.contains(Frontmatter.noteIDKey)
    }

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
