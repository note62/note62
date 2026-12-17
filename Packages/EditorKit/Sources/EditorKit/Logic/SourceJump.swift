import Foundation

/// Where the editor goes when the preview points at a place of the source (docs/04, "Výběr a vstup do editace"):
/// the range of some lines, or the cursor at the word that was clicked. Pure functions of the text.
enum SourceJump {
    /// The offset of the first character of the 0-based `line`. A line beyond the end gives the last line (an empty
    /// line after a final line break is not a line to go to).
    static func lineStart(_ line: Int, in text: NSString) -> Int {
        var start = 0
        var current = 0
        while current < max(0, line) {
            let next = text.range(of: "\n", range: NSRange(location: start, length: text.length - start))
            guard next.location != NSNotFound, next.location + 1 < text.length else { break }
            start = next.location + 1
            current += 1
        }
        return start
    }

    /// The characters of the lines `lines` (0-based, inclusive), with the line break of the last one.
    static func range(ofLines lines: ClosedRange<Int>, in text: NSString) -> NSRange {
        let start = lineStart(lines.lowerBound, in: text)
        let lastStart = max(start, lineStart(lines.upperBound, in: text))
        let end = NSMaxRange(text.lineRange(for: NSRange(location: lastStart, length: 0)))
        return NSRange(location: start, length: end - start)
    }

    /// The 0-based line the character at `location` is on.
    static func line(at location: Int, in text: NSString) -> Int {
        var count = 0
        var from = 0
        let end = min(max(location, 0), text.length)
        while from < end {
            let next = text.range(of: "\n", range: NSRange(location: from, length: end - from))
            if next.location == NSNotFound { break }
            count += 1
            from = next.location + 1
        }
        return count
    }

    /// The offset of the 0-based `column` (UTF-16 units, the prefixes of containers such as `> ` and `- ` counted) of
    /// the 0-based `line`, as the parser of the preview gave it; nil where the text has no such place (the note
    /// changed since, or the page was wrong), so that the caller goes the way of the word. The end of the line is a
    /// place; its line break is not.
    static func offset(line: Int, column: Int, in text: NSString) -> Int? {
        guard line >= 0, column >= 0 else { return nil }
        var start = 0
        for _ in 0..<line {
            let next = text.range(of: "\n", range: NSRange(location: start, length: text.length - start))
            guard next.location != NSNotFound else { return nil }
            start = next.location + 1
        }
        let rest = text.range(of: "\n", range: NSRange(location: start, length: text.length - start))
        let end = rest.location == NSNotFound ? text.length : rest.location
        return column <= end - start ? start + column : nil
    }

    /// Where the cursor goes for a click in the preview without a position from the parser: on `line`, in the `occurrence`-th (0-based) word `word` of what
    /// the preview shows of that line (``VisibleLine``), `offset` characters into it. A word that is not there (it came
    /// from an entity, a table) leaves the cursor at the start of the line.
    static func caret(line: Int, word: String?, occurrence: Int, offset: Int, in text: NSString) -> Int {
        let start = lineStart(line, in: text)
        guard let word, !word.isEmpty else { return start }
        let visible = VisibleLine(lineAt: start, in: text)
        guard let position = visible.position(ofWord: word, occurrence: occurrence, offset: offset) else {
            return start
        }
        return position
    }
}
