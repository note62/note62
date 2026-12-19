import Foundation

/// The language of the source of a data file that is colored in the preview.
public enum DataSourceLanguage: Sendable {
    case json
    case yaml
}

/// The source of a data file that cannot be shown as a tree (too large, or not valid), colored by its language
/// (#876). It is an HTML block like the tree, not a fenced block of code: the page has no highlighter, and the
/// indentation of every line is kept, as in the file.
extension DataTreeHTML {
    /// The largest source that is colored: every token is an element of the page, a bigger file is a plain block.
    public static let maxColoredBytes = 1024 * 1024

    /// The strip above the source of a file that is too large for the tree.
    public static func noticeStrip(_ text: String) -> String {
        "<div class=\"n62-data-notice\" style=\"\(noticeStyle)\">\(escape(text))</div>"
    }

    /// The colored source as one block (`<pre>`), `nil` when the text is over ``maxColoredBytes``. `firstLine` is the
    /// line of the preview its first line stands on (the strip in front of it takes lines): the page takes it for
    /// Option-click and for the scrolling that follows the editor.
    public static func source(_ text: String, language: DataSourceLanguage, firstLine: Int) -> String? {
        guard text.utf8.count <= maxColoredBytes else { return nil }
        var lines = Array(text.utf8).split(separator: 0x0A, omittingEmptySubsequences: false)
        if lines.last?.isEmpty == true { lines.removeLast() }
        var body: [UInt8] = []
        body.reserveCapacity(text.utf8.count * 2)
        for (index, var line) in lines.enumerated() {
            if index > 0 { body.append(0x0A) }
            if line.last == 0x0D { line = line.dropLast() }
            switch language {
            case .json: colorJSON(line, into: &body)
            case .yaml: colorYAML(line, into: &body)
            }
        }
        let head =
            "<pre class=\"n62-data-source\" data-line=\"\(firstLine)\" data-line-end=\"\(firstLine + max(lines.count, 1))\">"
        return head + "<code>" + string(of: body) + "</code></pre>"
    }

    // MARK: Tokens

    private static let stringStyle = "color:var(--n62-accent);"
    private static let numberStyle = "color:var(--n62-danger);"
    private static let literalStyle = "color:var(--n62-text-muted);font-weight:600;"
    private static let commentStyle = "color:var(--n62-text-muted);font-style:italic;"

    private static func span(_ style: String, _ bytes: ArraySlice<UInt8>, into out: inout [UInt8]) {
        out.append(contentsOf: "<span style=\"\(style)\">".utf8)
        appendEscaped(bytes, into: &out)
        out.append(contentsOf: "</span>".utf8)
    }

    /// The text of a line as HTML: the characters of HTML are escaped, and the line separators that a browser breaks
    /// a line at (U+2028, U+2029, U+0085, valid inside a JSON string) are shown as the mark of a line break, so a line
    /// of the file is one line of the page (their continuation would start at the first column).
    static func appendEscaped(_ bytes: ArraySlice<UInt8>, into out: inout [UInt8]) {
        var index = bytes.startIndex
        while index < bytes.endIndex {
            let byte = bytes[index]
            switch byte {
            case 0x26: out.append(contentsOf: "&amp;".utf8)
            case 0x3C: out.append(contentsOf: "&lt;".utf8)
            case 0x3E: out.append(contentsOf: "&gt;".utf8)
            case 0x22: out.append(contentsOf: "&quot;".utf8)
            case 0xE2 where isParagraphSeparator(bytes, at: index):
                out.append(contentsOf: lineBreakMark.utf8)
                index += 2
            case 0xC2 where index + 1 < bytes.endIndex && bytes[index + 1] == 0x85:
                out.append(contentsOf: lineBreakMark.utf8)
                index += 1
            default: out.append(byte)
            }
            index += 1
        }
    }

    /// U+2028 or U+2029 (E2 80 A8, E2 80 A9) at `index`.
    private static func isParagraphSeparator(_ bytes: ArraySlice<UInt8>, at index: Int) -> Bool {
        guard index + 2 < bytes.endIndex, bytes[index + 1] == 0x80 else { return false }
        return bytes[index + 2] == 0xA8 || bytes[index + 2] == 0xA9
    }

    static let lineBreakMark = "⏎"

    /// The end of a string that starts with a quote at `start` (after the closing quote, or the end of the line).
    private static func stringEnd(_ line: ArraySlice<UInt8>, from start: Int) -> Int {
        let quote = line[start]
        var index = start + 1
        while index < line.endIndex {
            if line[index] == 0x5C, quote == 0x22 { index += 2; continue }
            if line[index] == quote { return index + 1 }
            index += 1
        }
        return line.endIndex
    }

    private static func string(of bytes: some Sequence<UInt8>) -> String { String(bytes: bytes, encoding: .utf8) ?? "" }

    /// A number of YAML: digits with a sign, a point, an exponent or an underscore.
    private static func isNumber(_ bytes: ArraySlice<UInt8>) -> Bool {
        let allowed: [UInt8] = [0x2E, 0x2B, 0x2D, 0x65, 0x45, 0x5F]
        return bytes.contains(where: isDigit) && bytes.allSatisfy { isDigit($0) || allowed.contains($0) }
    }

    private static func isDigit(_ byte: UInt8) -> Bool { byte >= 0x30 && byte <= 0x39 }

    private static func isLetter(_ byte: UInt8) -> Bool { (byte | 0x20) >= 0x61 && (byte | 0x20) <= 0x7A }

    // MARK: JSON

    private static func colorJSON(_ line: ArraySlice<UInt8>, into out: inout [UInt8]) {
        var index = line.startIndex
        var plainStart = index
        func flush(to end: Int) {
            if plainStart < end { appendEscaped(line[plainStart..<end], into: &out) }
        }
        while index < line.endIndex {
            let byte = line[index]
            if byte == 0x22 {
                flush(to: index)
                let end = stringEnd(line, from: index)
                var next = end
                while next < line.endIndex, line[next] == 0x20 || line[next] == 0x09 { next += 1 }
                let isKey = next < line.endIndex && line[next] == 0x3A
                span(isKey ? keyStyle : stringStyle, line[index..<end], into: &out)
                index = end
                plainStart = end
            } else if isDigit(byte) || (byte == 0x2D && index + 1 < line.endIndex && isDigit(line[index + 1])) {
                flush(to: index)
                var end = index + 1
                while end < line.endIndex, isDigit(line[end]) || [0x2E, 0x65, 0x45, 0x2B, 0x2D].contains(line[end]) {
                    end += 1
                }
                span(numberStyle, line[index..<end], into: &out)
                index = end
                plainStart = end
            } else if isLetter(byte) {
                var end = index + 1
                while end < line.endIndex, isLetter(line[end]) { end += 1 }
                if ["true", "false", "null"].contains(string(of: line[index..<end])) {
                    flush(to: index)
                    span(literalStyle, line[index..<end], into: &out)
                    plainStart = end
                }
                index = end
            } else {
                index += 1
            }
        }
        flush(to: line.endIndex)
    }

    // MARK: YAML

    private static func colorYAML(_ line: ArraySlice<UInt8>, into out: inout [UInt8]) {
        var index = line.startIndex
        func isPrefix(_ position: Int) -> Bool {
            let byte = line[position]
            if byte == 0x20 || byte == 0x09 { return true }
            return byte == 0x2D && (position + 1 == line.endIndex || line[position + 1] == 0x20)
        }
        while index < line.endIndex, isPrefix(index) { index += 1 }
        let trimmed = line[index...]
        if trimmed.first == 0x23 {
            appendEscaped(line[line.startIndex..<index], into: &out)
            span(commentStyle, trimmed, into: &out)
            return
        }
        if line.starts(with: [0x2D, 0x2D, 0x2D]) || line.starts(with: [0x2E, 0x2E, 0x2E]) {
            span(literalStyle, line, into: &out)
            return
        }
        appendEscaped(line[line.startIndex..<index], into: &out)
        // a key: `name:` or `"name":` followed by a space or the end of the line
        var keyEnd = index
        if index < line.endIndex, line[index] == 0x22 || line[index] == 0x27 {
            keyEnd = stringEnd(line, from: index)
        } else {
            while keyEnd < line.endIndex, line[keyEnd] != 0x3A, !(line[keyEnd] == 0x23 && keyEnd > index) {
                keyEnd += 1
            }
        }
        if keyEnd < line.endIndex, line[keyEnd] == 0x3A, keyEnd + 1 == line.endIndex || line[keyEnd + 1] == 0x20 {
            span(keyStyle, line[index..<keyEnd], into: &out)
            appendEscaped(line[keyEnd..<(keyEnd + 1)], into: &out)
            colorYAMLValue(line[(keyEnd + 1)...], into: &out)
        } else {
            colorYAMLValue(line[index...], into: &out)
        }
    }

    /// A value of YAML: a string in quotes, a number, a word of YAML, plain text, and a comment after it.
    private static func colorYAMLValue(_ value: ArraySlice<UInt8>, into out: inout [UInt8]) {
        var start = value.startIndex
        while start < value.endIndex, value[start] == 0x20 { start += 1 }
        appendEscaped(value[value.startIndex..<start], into: &out)
        var end = value.endIndex
        if start < value.endIndex, value[start] == 0x22 || value[start] == 0x27 {
            end = stringEnd(value, from: start)
        } else {
            var cursor = start
            while cursor < value.endIndex {
                if value[cursor] == 0x23, cursor == start || value[cursor - 1] == 0x20 { break }
                cursor += 1
            }
            end = cursor
            while end > start, value[end - 1] == 0x20 { end -= 1 }
        }
        let scalar = value[start..<end]
        if !scalar.isEmpty {
            let word = string(of: scalar).lowercased()
            if value[start] == 0x22 || value[start] == 0x27 {
                span(stringStyle, scalar, into: &out)
            } else if ["true", "false", "null", "~", "yes", "no"].contains(word) {
                span(literalStyle, scalar, into: &out)
            } else if isNumber(scalar) {
                span(numberStyle, scalar, into: &out)
            } else {
                appendEscaped(scalar, into: &out)
            }
        }
        var tail = end
        while tail < value.endIndex, value[tail] == 0x20 { tail += 1 }
        appendEscaped(value[end..<tail], into: &out)
        if tail < value.endIndex {
            if value[tail] == 0x23 {
                span(commentStyle, value[tail...], into: &out)
            } else {
                appendEscaped(value[tail...], into: &out)
            }
        }
    }

    private static let noticeStyle =
        "margin:0 0 0.8em;padding:0.5em 0.8em;border-left:4px solid var(--n62-accent);"
        + "background:var(--n62-chrome);color:var(--n62-text-muted);font-weight:600;"
}
