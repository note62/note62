import Foundation
import MarkdownKit

/// Where a property is in the lines of a note, and what can be said about it for certain.
///
/// The editor changes lines, and a line alone cannot tell what it is (`? x` or `# x` can be text of a scalar,
/// and a `#` can be part of a value). So it never guesses, and a doubt costs only the property it is about:
///
/// - The YAML parser (Yams, through `FrontmatterEntry`) says which line a key is on and how its value is
///   written (plain, quoted, block scalar). Everything else is read from the text only where it is certain.
/// - A comment at the end of the first line is kept only when that line is unambiguous: a plain scalar on one line
///   (no tag, anchor, alias, quote or flow collection), one quoted string that closes on the line, or an empty
///   value (`key: # comment`). In every other case the comment is not carried over; the value is rewritten
///   without it. A comment is never made out of a part of a value.
/// - A property whose range of lines is not certain is refused (`.unsure`), the others stay editable: a complex
///   key indicator (`? `) at the start of a line in or at its range, or a quoted or nested value that ends with
///   indented `#` lines (they may be text of a scalar).
extension FrontmatterEditing.Layout {
    enum Location: Equatable {
        /// There is no such property.
        case absent
        /// The property is there, but its lines cannot be told for certain: it is not edited.
        case unsure
        /// The lines of the property and the comment at the end of the first one, which is to be kept.
        case found(range: Range<Int>, comment: String?)
    }

    /// The lines of the property: from its key to the end of its value. Comments and blank lines after the
    /// value stay out of the range (they belong to the file, not to the value); a block scalar (`|`, `>`) keeps
    /// all its indented lines, a `#` among them is text.
    func locate(_ key: String) -> Location {
        guard let index = entries.lastIndex(where: { $0.key == key }), let closing else { return .absent }
        let entry = entries[index]
        let start = entry.line
        let limit = min(index + 1 < entries.count ? entries[index + 1].line : closing, lines.count)
        guard start < limit else { return .unsure }
        // The `?` of a complex key is on the key's line or, alone, on the line before the key node; inside the
        // range it can also be text of a scalar, which is as good as a doubt.
        if (start..<limit).contains(where: { Self.isComplexKeyIndicator(lines[$0]) }) { return .unsure }
        // Only at the start of the line: the lines of a block scalar are indented, so a lone `?` in one is text.
        let previous = start > 0 ? lines[start - 1] : ""
        if previous.hasPrefix("?"), previous.trimmingCharacters(in: .whitespacesAndNewlines) == "?" { return .unsure }
        let value = valueText(line: start, key: key)
        // A block scalar with its header on the key line has text from the next line on. With the header on a line
        // of its own (`a:` then `|`) comments may come first; the first other line is the header, then the text.
        var inBlock = false
        if entry.scalarStyle == .block {
            // A key that is not written plain says nothing about where its header is.
            guard let value else { return .unsure }
            inBlock = Self.hasBlockHeader(value)
        }
        var end = start + 1
        var trailingIndentedComment = false
        var line = start + 1
        while line < limit {
            let text = lines[line].trimmingCharacters(in: .whitespacesAndNewlines)
            let indented = lines[line].first.map { $0 == " " || $0 == "\t" } ?? false
            if entry.scalarStyle == .block {
                if text.isEmpty { line += 1; continue }
                if !inBlock, text.hasPrefix("#") { line += 1; continue }
                if !indented { break }
                inBlock = true  // the header line, then the text (a `#` line in it is text)
                end = line + 1
            } else if !text.isEmpty, !text.hasPrefix("#") {
                end = line + 1
                trailingIndentedComment = false
            } else if text.hasPrefix("#"), indented {
                trailingIndentedComment = true
            }
            line += 1
        }
        let range = start..<end
        if trailingIndentedComment, entry.scalarStyle != .plain {
            // Indented `#` lines after a quoted or nested value may be the end of a scalar; only a quoted
            // string that closes on its own line is known to be over.
            guard entry.scalarStyle == .quoted, let value, Self.closingQuote(in: Self.trimmed(value)) != nil else {
                return .unsure
            }
        }
        return .found(range: range, comment: keptComment(entry, range: range, value: value))
    }

    /// True when the text after `key:` has a block scalar indicator (`|`, `>-`, after a tag or an anchor).
    private static func hasBlockHeader(_ value: Substring) -> Bool {
        let word = value.split(whereSeparator: { $0 == " " || $0 == "\t" })
            .first { !$0.hasPrefix("!") && !$0.hasPrefix("&") }
        return word.map { $0.hasPrefix("|") || $0.hasPrefix(">") } ?? false
    }

    /// `text` without the blanks at its start.
    private static func trimmed(_ text: Substring) -> Substring { text.drop { $0 == " " || $0 == "\t" } }

    /// A line that starts with `?` and a blank (or nothing): the indicator of a complex mapping key.
    static func isComplexKeyIndicator(_ line: String) -> Bool {
        line.hasPrefix("?") && (line.dropFirst().first.map { $0 == " " || $0 == "\t" || $0.isNewline } ?? true)
    }

    /// The text after `key:` on its line (without the terminator), or nil when the line does not start with the
    /// key written plain, so that nothing is known about where the value begins.
    private func valueText(line: Int, key: String) -> Substring? {
        let text = lines[line].trimmingCharacters(in: .newlines)
        guard text.hasPrefix(key + ":") else { return nil }
        let rest = text.dropFirst(key.count + 1)
        return rest.isEmpty || rest.first == " " || rest.first == "\t" ? Substring(rest) : nil
    }

    private func keptComment(_ entry: FrontmatterEntry, range: Range<Int>, value: Substring?) -> String? {
        guard let value else { return nil }
        let trimmed = Self.trimmed(value)
        guard let first = trimmed.first, trimmed.startIndex > value.startIndex else { return nil }
        if first == "#" { return String(value) }  // an empty value: the comment is all that follows the key
        guard range.count == 1 else { return nil }
        if first == "\"" || first == "'" {
            guard entry.scalarStyle == .quoted, let after = Self.closingQuote(in: trimmed) else { return nil }
            let rest = trimmed[after...]
            let tail = rest.drop { $0 == " " || $0 == "\t" }
            return tail.first == "#" && rest.first != "#" ? String(rest) : nil
        }
        guard entry.scalarStyle == .plain, Self.startsPlainScalar(trimmed) else { return nil }
        var previous: Character = " "
        var index = trimmed.startIndex
        while index < trimmed.endIndex {
            let character = trimmed[index]
            if character == "#", previous == " " || previous == "\t" {
                var from = index
                while from > trimmed.startIndex, " \t".contains(trimmed[trimmed.index(before: from)]) {
                    from = trimmed.index(before: from)
                }
                return String(trimmed[from...])
            }
            previous = character
            index = trimmed.index(after: index)
        }
        return nil
    }

    /// True when `text` can only be the start of a plain scalar: no tag, anchor, alias, directive, flow
    /// collection, block scalar header, quote or indicator that is followed by a blank.
    private static func startsPlainScalar(_ text: Substring) -> Bool {
        guard let first = text.first else { return false }
        if "!&*[{|>%@`'\"#,]}".contains(first) { return false }
        if "-?:".contains(first) {
            let next = text.dropFirst().first
            return next != nil && next != " " && next != "\t"
        }
        return true
    }

    /// The index after the closing quote of the quoted string that `text` starts with, nil when it does not
    /// close on this line. `''` is a literal apostrophe in apostrophes; `\` escapes in double quotes.
    static func closingQuote(in text: Substring) -> Substring.Index? {
        guard let open = text.first, open == "\"" || open == "'" else { return nil }
        var index = text.index(after: text.startIndex)
        while index < text.endIndex {
            let character = text[index]
            if open == "\"", character == "\\" {
                index = text.index(after: index)
                if index == text.endIndex { return nil }
            } else if character == open {
                let next = text.index(after: index)
                if open == "'", next < text.endIndex, text[next] == "'" {
                    index = next
                } else {
                    return next
                }
            }
            index = text.index(after: index)
        }
        return nil
    }
}
