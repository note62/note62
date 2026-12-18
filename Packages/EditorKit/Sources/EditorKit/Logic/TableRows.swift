import Foundation
import MarkdownKit

/// What a command does with the row of a table at the caret (docs/03, „Tabulky“).
public enum TableRowAction: Sendable, Equatable, CaseIterable {
    case insertAbove
    case insertBelow
    case delete
}

/// The rows of a table as the editing commands see them: a row split into its prefix (quotes, a list marker,
/// indentation) and its cells, and the place of the caret in it. Shared by the commands for rows (this file and
/// `TableRows+Commands.swift`) and meant for the commands for columns, which need the same two things: the cells
/// of every row with absolute offsets, and the cell the caret is in.
///
/// Cells are those of `TableAlign` (`\|` and a pipe in a code span are no boundary, `||` is a colspan), so a row
/// is read here as the aligner and the preview read it. The table is found by looking at the lines around the
/// caret (a header, a delimiter row, rows up to a line that is no row), as `TableAlign` does, but inside quotes
/// and list items too: only lines with the same number of quotes belong together. Whether the caret line is a
/// table at all (and not code, say) is told by the context of the key or by ``isTableLine(in:at:)``.
enum TableRows {
    struct Row {
        /// The line without its terminator, and with it.
        var line: NSRange
        var full: NSRange
        /// Where the row proper starts, after quotes, a list marker and indentation.
        var start: Int
        /// The cells with offsets in the text of the note.
        var cells: [TableAlign.Cell]
        /// The line starts a list item: the table of the previous item ends above it.
        var startsItem = false
        /// The line starts another block (a heading, a fence, math, a comment), which ends the table above it.
        var startsBlock = false

        var end: Int { line.location + line.length }
    }

    struct Table {
        var rows: [Row]
        /// The index of the delimiter row in `rows`; the header is the row before it.
        var delimiter: Int
        /// The row of the caret.
        var caret: Int

        var columnCount: Int { rows[delimiter].cells.count }
        var isCaretInBody: Bool { caret > delimiter }
    }

    // MARK: Finding the table

    /// The table around `caret`, `nil` when the line of the caret is no row of one.
    static func locate(in text: NSString, caret: Int) -> Table? {
        guard let start = row(in: text, at: min(max(caret, 0), text.length)), !start.startsBlock else { return nil }
        let depth = lineShape(of: text.substring(with: start.line)).quoteDepth
        func sameQuote(_ row: Row?) -> Row? {
            guard let row, lineShape(of: text.substring(with: row.line)).quoteDepth == depth else { return nil }
            return row
        }
        var above: [Row] = []
        var current = start
        func lineAbove(_ row: Row) -> Row? {
            guard row.line.location > 0, !row.startsItem else { return nil }
            return sameQuote(Self.row(in: text, at: row.line.location - 1)).flatMap { $0.startsBlock ? nil : $0 }
        }
        while let previous = lineAbove(current) {
            above.append(previous)
            current = previous
        }
        var below: [Row] = []
        current = start
        func lineBelow(_ row: Row) -> Row? {
            let next = row.full.location + row.full.length
            guard next < text.length, let below = sameQuote(Self.row(in: text, at: next)), !below.startsItem,
                !below.startsBlock
            else {
                return nil
            }
            return below
        }
        while let next = lineBelow(current) {
            below.append(next)
            current = next
        }
        var rows = Array(above.reversed()) + [start] + below
        let caretRow = above.count
        // A table in a list item ends where a line is not indented to the item any more (a paragraph below it).
        guard let rows = rowsInContainer(rows, caret: caretRow, in: text) else { return nil }
        for index in 1..<max(rows.count, 1) {
            guard TableAlign.alignments(of: rows[index].cells) != nil,
                rows[index - 1].cells.count == rows[index].cells.count
            else { continue }
            // The first delimiter row makes the header; the caret has to be in the table, not above its header.
            // A multiline row (a backslash at the end of a line joins it with the next one) is left alone.
            guard caretRow >= index - 1, !rows[(index - 1)...].contains(where: { continuesRow($0, in: text) }) else {
                return nil
            }
            return Table(rows: Array(rows[(index - 1)...]), delimiter: 1, caret: caretRow - (index - 1))
        }
        return nil
    }

    private static func rowsInContainer(_ rows: [Row], caret: Int, in text: NSString) -> [Row]? {
        guard rows[0].startsItem else { return rows }
        let indent = columns(of: rows[0], in: text)
        let outside = rows.indices.dropFirst().first { columns(of: rows[$0], in: text) < indent }
        guard let outside else { return rows }
        return caret < outside ? Array(rows[..<outside]) : nil
    }

    /// How far the row proper is from the start of its line in columns (a tab is four).
    private static func columns(of row: Row, in text: NSString) -> Int {
        (row.line.location..<row.start).reduce(0) { $0 + (text.character(at: $1) == TableAlign.tab ? 4 : 1) }
    }

    /// The row on the line with `location`, `nil` for a line without a pipe.
    static func row(in text: NSString, at location: Int) -> Row? {
        let parts = text.lineParts(at: location)
        let line = text.substring(with: parts.content)
        let end = parts.content.location + parts.content.length
        var start = parts.content.location + min(TableNavigation.prefixLength(of: line), (line as NSString).length)
        func cells(from start: Int) -> [TableAlign.Cell] {
            TableAlign.cells(
                of: TableAlign.Line(start: start, contentEnd: end, end: parts.full.location + parts.full.length),
                in: text)
        }
        var result = cells(from: start)
        var startsItem = ListLine.parse(line) != nil
        // `- | -` is a list item to the prefix, but the delimiter row of a table without outer pipes to the preview.
        if ListLine.parse(line) != nil {
            let quoted = parts.content.location + plainPrefixLength(of: line)
            let alternative = cells(from: quoted)
            if TableAlign.alignments(of: alternative) != nil, alternative.count > result.count {
                start = quoted
                result = alternative
                startsItem = false
            }
        }
        guard !TableAlign.pipes(in: text, NSRange(location: start, length: end - start), from: start).isEmpty else {
            return nil
        }
        return Row(
            line: parts.content, full: parts.full, start: start, cells: result, startsItem: startsItem,
            startsBlock: startsBlock(at: start, in: text))
    }

    /// A heading, a code fence, display math, a comment or a caption at the start of a row: the tokenizer ends a table at them.
    private static func startsBlock(at start: Int, in text: NSString) -> Bool {
        let end = NSMaxRange(text.lineParts(at: start).content)
        let line = text.substring(with: NSRange(location: start, length: end - start))
        if line.hasPrefix("```") || line.hasPrefix("~~~") || line.hasPrefix("$$") || opensCommentBlock(line) {
            return true
        }
        if TableAlign.isCaption(text, NSRange(location: start, length: end - start), at: start) { return true }
        let hashes = line.prefix { $0 == "#" }.count
        return (1...6).contains(hashes) && (line.count == hashes || line.dropFirst(hashes).first == " ")
    }

    /// A line that starts with `%%` and leaves a comment open (an odd number of `%%` in it). An inline comment in a
    /// cell (`%%x%% c | d`) closes on the line and is no boundary of the table.
    private static func opensCommentBlock(_ line: String) -> Bool {
        guard line.hasPrefix("%%") else { return false }
        return (line.components(separatedBy: "%%").count - 1) % 2 == 1
    }

    /// How many characters at the start of a line are quote markers, indentation and the spaces after them.
    static func plainPrefixLength(of line: String) -> Int {
        let units = Array(line.utf16)
        var keep = 0
        while true {
            var cursor = keep
            while cursor < units.count, units[cursor] == 0x20 || units[cursor] == 0x09 { cursor += 1 }
            guard cursor < units.count, units[cursor] == 0x3E else { return keep == 0 ? cursor : keep }
            cursor += 1
            if cursor < units.count, units[cursor] == 0x20 { cursor += 1 }
            keep = cursor
        }
    }

    private static func continuesRow(_ row: Row, in text: NSString) -> Bool {
        var end = row.end
        while end > row.line.location, TableAlign.isBlank(text.character(at: end - 1)) { end -= 1 }
        return end > row.line.location && text.character(at: end - 1) == TableAlign.backslash
    }

    /// Whether the line at `location` can be a line of a table: the tokenizer takes it for one, or it is one of the
    /// tables the tokenizer does not know and `TableAlign` finds (`a | b` over `- | -`, a pipe in a code span in the
    /// header). Code, frontmatter, comments, raw HTML and a line that only has a pipe in it are not.
    ///
    /// Only a window of the note is read, never all of it (Enter and Tab ask on every key): the run of lines with a
    /// pipe around `location` (the table) and ``contextLines`` lines above it, where an HTML block that makes the
    /// table text can start (one that starts higher up is not seen). Fences and comments further away are counted
    /// by their markers, not tokenized.
    static func isTableLine(in text: NSString, at location: Int) -> Bool {
        let range = window(in: text, around: location)
        var prefix = ""
        // A fence or a comment that opens above the window (and a comment that closes below it) is not seen by the
        // tokenizer, which would take the closing marker for an opening one: the window gets the missing marker.
        if range.location > 0 {
            let above = NSRange(location: 0, length: range.location)
            if markerCount(of: "```", in: text, range: above, atLineStart: true) % 2 == 1 { prefix += "```\n" }
            if markerCount(of: "~~~", in: text, range: above, atLineStart: true) % 2 == 1 { prefix += "~~~\n" }
            if markerCount(of: "%%", in: text, range: above, atLineStart: false) % 2 == 1 { prefix += "%%\n" }
        }
        var part = (prefix + text.substring(with: range)) as NSString
        let end = NSMaxRange(range)
        let inside = markerCount(
            of: "%%", in: part, range: NSRange(location: 0, length: part.length), atLineStart: false)
        let below = NSRange(location: end, length: text.length - end)
        let closesBelow =
            end < text.length && text.range(of: "%%", options: .literal, range: below).location != NSNotFound
        if inside % 2 == 1, closesBelow {
            part = (part as String + "\n%%") as NSString
        }
        return isTableLine(inWindow: part, at: location - range.location + (prefix as NSString).length)
    }

    /// How many times `marker` is in `range` (at the start of a line after up to three spaces when `atLineStart`).
    private static func markerCount(of marker: String, in text: NSString, range: NSRange, atLineStart: Bool) -> Int {
        var count = 0
        var from = range.location
        while from < NSMaxRange(range) {
            let rest = NSRange(location: from, length: NSMaxRange(range) - from)
            let found = text.range(of: marker, options: .literal, range: rest)
            guard found.location != NSNotFound else { break }
            from = NSMaxRange(found)
            if atLineStart {
                var index = found.location
                while index > 0, found.location - index < 4, text.character(at: index - 1) == TableAlign.space {
                    index -= 1
                }
                guard index == 0 || text.character(at: index - 1) == 0x0A || text.character(at: index - 1) == 0x0D
                else { continue }
            }
            count += 1
        }
        return count
    }

    /// How many lines above a table are read to tell whether it is in a comment, an HTML block or code.
    static let contextLines = 100

    static func window(in text: NSString, around location: Int) -> NSRange {
        let caret = min(max(location, 0), text.length)
        var top = text.lineParts(at: caret).full.location
        while top > 0, hasPipe(text.lineParts(at: top - 1).content, in: text) {
            top = text.lineParts(at: top - 1).full.location
        }
        for _ in 0..<contextLines where top > 0 { top = text.lineParts(at: top - 1).full.location }
        var bottom = NSMaxRange(text.lineParts(at: caret).full)
        while bottom < text.length, hasPipe(text.lineParts(at: bottom).content, in: text) {
            bottom = NSMaxRange(text.lineParts(at: bottom).full)
        }
        if bottom < text.length { bottom = NSMaxRange(text.lineParts(at: bottom).full) }
        return NSRange(location: top, length: bottom - top)
    }

    private static func hasPipe(_ range: NSRange, in text: NSString) -> Bool {
        text.range(of: "|", options: .literal, range: range).location != NSNotFound
    }

    private static func isTableLine(inWindow text: NSString, at location: Int) -> Bool {
        let parts = text.lineParts(at: location)
        let range = parts.content.location..<(parts.content.location + max(parts.content.length, 1))
        let lines = TableAlign.scanLines(text)
        guard let index = TableAlign.lineIndex(of: location, in: lines), !lines[index].isHTML else { return false }
        if lines[index].isCandidate { return true }
        return MarkdownTokenizer(text as String).tokens.contains { token in
            switch token.kind {
            case .tableHeader, .tableDelimiter, .tableRow, .tableSeparator:
                return token.range.lowerBound < range.upperBound && token.range.upperBound > range.lowerBound
            default:
                return false
            }
        }
    }

    // MARK: The caret in a row

    /// The cell that `position` is in: the one whose part between the pipes holds it, the first one before the
    /// first pipe and the last one after the last pipe.
    static func cellIndex(at position: Int, in row: Row) -> Int {
        guard let first = row.cells.first else { return 0 }
        if position < first.rawStart { return 0 }
        return row.cells.firstIndex { $0.rawStart <= position && position <= $0.rawEnd } ?? row.cells.count - 1
    }

    /// Where the caret goes when it is put into a cell: the start of its text, or the middle of an empty one
    /// (after the space that `| |` has).
    static func caretPosition(in cell: TableAlign.Cell) -> Int {
        cell.contentStart < cell.contentEnd ? cell.contentStart : cell.rawStart + (cell.rawEnd > cell.rawStart ? 1 : 0)
    }

    /// The caret in the same column of `row`, or at the end of the row when it has no cells.
    static func caretPosition(inColumn column: Int, of row: Row) -> Int {
        guard !row.cells.isEmpty else { return row.end }
        return caretPosition(in: row.cells[min(column, row.cells.count - 1)])
    }

    // MARK: A new row

    /// What a row that follows `row` starts with: its quotes and indentation; the marker of a list item becomes
    /// spaces of the same width, so the new row stays in the item.
    static func continuationPrefix(of row: Row, in text: NSString) -> String {
        let line = text.substring(with: row.line)
        let prefix = (line as NSString).substring(to: row.start - row.line.location)
        guard let item = ListLine.parse(line) else { return prefix }
        return item.prefix + String(repeating: " ", count: max(0, (prefix as NSString).length - item.markerStart))
    }

    /// An empty row of `columns` cells: `| | |`.
    static func emptyRow(columns: Int) -> String {
        "|" + String(repeating: " |", count: max(columns, 1))
    }

    /// The line break the row ends with; for the last line of the note that of the first line break in it (`\n`
    /// when there is none).
    static func terminator(of row: Row, in text: NSString) -> String {
        if row.full.length > row.line.length {
            return text.substring(with: NSRange(location: row.end, length: row.full.length - row.line.length))
        }
        let all = text as String
        if let index = all.firstIndex(where: { $0 == "\r\n" || $0 == "\n" || $0 == "\r" }) { return String(all[index]) }
        return "\n"
    }
}
