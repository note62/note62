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
            // A flow mapping: the value of the key has to be whole in the line of its entry.
            guard let line = self.keyLine(lines.first ?? entry.line).map(String.init),
                let range = Self.flowValueRange(in: line)
            else { return .unreadable }
            let written = String(line[range])
            guard case .string = entry.value else { return .valid(written) }
            // A plain string is the text as written; a quoted one has to close in the line.
            if let quote = written.first, quote == "\"" || quote == "'" {
                return written.count > 1 && written.last == quote ? .valid(text) : .unreadable
            }
            return written == text ? .valid(text) : .unreadable
        }
        guard let keyLine = lines.first, !continues(after: keyLine) else { return .unreadable }
        // A number, a date or a boolean is the ID as written: `007` is not `7`.
        if case .string = entry.value { return .valid(text) }
        let written = self.keyLine(keyLine).map(Self.plainValue) ?? ""
        return written.isEmpty ? .unreadable : .valid(written)
    }

    /// Where the value of the `id` key is written in a line of a flow mapping (`{title: A, id: 007}`, or a line of one
    /// over several lines): from after the colon to the next `,` or `}` of the mapping, quotes and nested values
    /// skipped. Nil when the line has no such key or the value does not end in it.
    static func flowValueRange(in line: String) -> Range<String.Index>? {
        let opensMapping = line.drop { $0 == " " || $0 == "\t" }.first == "{"
        var depth = opensMapping ? 0 : 1
        var expectsKey = !opensMapping
        // A quote opens a quoted scalar only where a scalar starts: `John's notes` is plain text.
        var scalarStarts = true
        var found: Range<String.Index>?
        var valueStart: String.Index?
        var index = line.startIndex
        while index < line.endIndex {
            let character = line[index]
            if character == " " || character == "\t" {
                index = line.index(after: index)
                continue
            }
            if expectsKey, depth == 1 {
                expectsKey = false
                if let start = keyValueStart(in: line, at: index) {
                    (valueStart, scalarStarts, index) = (start, true, start)
                    continue
                }
            }
            if (character == "\"" || character == "'") && scalarStarts {
                index = afterQuoted(line, from: index)
                scalarStarts = false
                continue
            }
            scalarStarts = "{[}],:".contains(character)
            switch character {
            case "{", "[":
                depth += 1
                if depth == 1 { expectsKey = true }
            case "}", "]", ",":
                if depth == 1, let start = valueStart {
                    found = trimmed(start..<index, in: line)
                    valueStart = nil
                }
                if character != "," { depth -= 1 } else if depth == 1 { expectsKey = true }
            default: break
            }
            index = line.index(after: index)
        }
        // A value still open at the end of the line goes on in the next one.
        guard valueStart == nil, let found, !found.isEmpty else { return nil }
        return found
    }

    /// The index after the quoted scalar that opens at `index` (`\"` escapes in double quotes, `''` is an apostrophe
    /// in single ones); the end of the line when it does not close in it.
    private static func afterQuoted(_ line: String, from index: String.Index) -> String.Index {
        let quote = line[index]
        var index = line.index(after: index)
        while index < line.endIndex {
            let character = line[index]
            let next = line.index(after: index)
            if quote == "\"", character == "\\" {
                index = next < line.endIndex ? line.index(after: next) : next
            } else if character == quote, quote == "'", next < line.endIndex, line[next] == "'" {
                index = line.index(after: next)
            } else if character == quote {
                return next
            } else {
                index = next
            }
        }
        return line.endIndex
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

    private static func trimmed(_ range: Range<String.Index>, in line: String) -> Range<String.Index> {
        var end = range.upperBound
        while end > range.lowerBound, line[line.index(before: end)] == " " || line[line.index(before: end)] == "\t" {
            end = line.index(before: end)
        }
        return range.lowerBound..<end
    }

    /// Whether the value that starts on `line` goes on in the next one (a deeper line that is no comment).
    private func continues(after line: Int) -> Bool {
        guard let next = keyLine(line + 1) else { return false }
        let content = next.drop { $0 == " " || $0 == "\t" }
        guard !content.isEmpty, content.first != "#" else { return false }
        return next.prefix { $0 == " " }.count > rootIndent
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
