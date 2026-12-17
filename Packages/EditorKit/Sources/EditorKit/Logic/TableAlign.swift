import Foundation

/// The command „Zarovnat tabulku“ (docs/02, section Tabulky): pads the cells of the table at the selection with
/// spaces so that the pipes of all rows stand in the same columns. A pure function over the text.
///
/// What it keeps, on purpose:
/// - The dashes and colons of every cell of the delimiter row stay as they are (only spaces are added around them),
///   so the ratio of their lengths, which the preview takes as the recommended widths of the columns, is the same
///   and cells of the same length stay the same length.
/// - A zero-length cell (`||`) is the colspan of MultiMarkdown: it stays without any space, and the cell before it
///   is padded to the width of all the columns it covers.
/// - `\|` is no boundary of a cell, a `|` inside a code span is (as in the parser of `MarkdownKit`).
/// - A row with fewer cells keeps them (an empty cell added at its end would become a colspan), a row with more
///   cells keeps all of them.
public enum TableAlign {
    /// The edit that aligns the table around `selection.location`, or `nil` when the caret is not in a table
    /// (a table in a fenced code block or in a quote is not one here) or the table is aligned already.
    public static func edit(in text: NSString, selection: NSRange) -> TextEdit? {
        let lines = scanLines(text)
        guard let caretLine = lineIndex(of: selection.location, in: lines), lines[caretLine].isCandidate,
            let table = findTable(in: lines, text: text, around: caretLine)
        else { return nil }
        return align(table, lines: lines, text: text, selection: selection)
    }

    // MARK: Cells

    struct Cell {
        var text: String
        /// Offsets in the text of the note: the part between the pipes, the trimmed text inside it.
        var rawStart: Int
        var rawEnd: Int
        var contentStart: Int
        var contentEnd: Int
        /// Nothing at all between two pipes: the colspan of MultiMarkdown.
        var isSpan: Bool
    }

    /// The cells of a row as the parser of `MarkdownKit` takes them: a leading and a trailing pipe are optional,
    /// an empty first or last part is no cell.
    static func cells(of line: Line, in text: NSString) -> [Cell] {
        let range = NSRange(location: line.start, length: line.contentEnd - line.start)
        let from = line.start + indent(text, range)
        let bounds = [from - 1] + pipes(in: text, range, from: from) + [line.contentEnd]
        var result: [Cell] = []
        for k in 0..<(bounds.count - 1) {
            let rawStart = bounds[k] + 1
            let rawEnd = bounds[k + 1]
            var lo = rawStart
            var hi = rawEnd
            while lo < hi, isBlank(text.character(at: lo)) { lo += 1 }
            while hi > lo, isBlank(text.character(at: hi - 1)) { hi -= 1 }
            if lo == hi, k == 0 || k == bounds.count - 2 { continue }
            result.append(
                Cell(
                    text: text.substring(with: NSRange(location: lo, length: hi - lo)), rawStart: rawStart,
                    rawEnd: rawEnd, contentStart: lo, contentEnd: hi, isSpan: rawStart == rawEnd && k > 0))
        }
        return result
    }

    enum Side { case left, right, center }

    /// The alignments of a delimiter row, `nil` when a cell is not `:?-+:?`.
    static func alignments(of cells: [Cell]) -> [Side]? {
        guard !cells.isEmpty else { return nil }
        var result: [Side] = []
        for cell in cells {
            let chars = Array(cell.text.utf16)
            var k = 0
            let leading = k < chars.count && chars[k] == 0x3A
            if leading { k += 1 }
            let dashes = k
            while k < chars.count, chars[k] == 0x2D { k += 1 }
            guard k > dashes else { return nil }
            let trailing = k < chars.count && chars[k] == 0x3A
            if trailing { k += 1 }
            guard k == chars.count else { return nil }
            result.append(leading && trailing ? .center : trailing ? .right : .left)
        }
        return result
    }

    // MARK: Finding the table

    private struct Table {
        var first: Int
        var last: Int
        var delimiter: Int
        var sides: [Side]
    }

    private static func findTable(in lines: [Line], text: NSString, around caret: Int) -> Table? {
        var top = caret
        while top > 0, lines[top - 1].isCandidate { top -= 1 }
        var bottom = caret
        while bottom + 1 < lines.count, lines[bottom + 1].isCandidate { bottom += 1 }
        guard top < bottom else { return nil }
        for delimiter in (top + 1)...bottom {
            let marks = cells(of: lines[delimiter], in: text)
            guard let sides = alignments(of: marks), cells(of: lines[delimiter - 1], in: text).count == marks.count
            else { continue }
            // The first delimiter row makes the header; the caret has to be in the table, not above its header.
            // A multiline row (a backslash at the end of a line joins it with the next one) is left alone.
            guard caret >= delimiter - 1, !lines[(delimiter - 1)...bottom].contains(where: \.continuesRow) else {
                return nil
            }
            return Table(first: delimiter - 1, last: bottom, delimiter: delimiter, sides: sides)
        }
        return nil
    }

    // MARK: Aligning

    private struct Group {
        var head: Int
        var span: Int
    }

    /// The cells of a row with every colspan joined to the cell before it.
    private static func groups(of row: [Cell]) -> [Group] {
        var result: [Group] = []
        for (j, cell) in row.enumerated() {
            if cell.isSpan, !result.isEmpty {
                result[result.count - 1].span += 1
            } else {
                result.append(Group(head: j, span: 0))
            }
        }
        return result
    }

    private static func align(_ table: Table, lines: [Line], text: NSString, selection: NSRange) -> TextEdit? {
        let parsed = (table.first...table.last).map { cells(of: lines[$0], in: text) }
        let delimiterRow = table.delimiter - table.first
        let widths = columnWidths(parsed, delimiterRow: delimiterRow)

        let headerLine = lines[table.first]
        let indentLength = indent(
            text, NSRange(location: headerLine.start, length: headerLine.contentEnd - headerLine.start))
        let indentText = String(repeating: " ", count: indentLength)
        var output = ""
        var length = 0
        var rowEnds: [Int] = []
        var rowStarts: [Int] = []
        var contentStarts: [[Int]] = []
        func append(_ piece: String) {
            output += piece
            length += piece.utf16.count
        }
        for (rowNumber, row) in parsed.enumerated() {
            rowStarts.append(length)
            if startsWithSpan(row) {
                // `|| x |`: the preview puts `x` in the first column, which padding could not keep; the row stays.
                let line = lines[table.first + rowNumber]
                let kept = rowNumber + 1 < parsed.count ? line.end : line.contentEnd
                append(text.substring(with: NSRange(location: line.start, length: kept - line.start)))
                rowEnds.append(length - (kept - line.contentEnd))
                contentStarts.append([Int](repeating: 0, count: row.count))
                continue
            }
            append(indentText + "|")
            var starts = [Int](repeating: 0, count: row.count)
            for group in groups(of: row) {
                let covered = group.head...(group.head + group.span)
                let total = covered.reduce(0) { $0 + widths[$1] } + 2 * group.span
                let content = row[group.head].text
                let padding = max(0, total - displayWidth(content))
                let side = group.head < table.sides.count ? table.sides[group.head] : .left
                let lead = side == .left ? 0 : side == .right ? padding : padding / 2
                starts[group.head] = length + 1 + lead
                append(
                    " " + String(repeating: " ", count: lead) + content
                        + String(repeating: " ", count: padding - lead) + " ")
                let end = length
                append(String(repeating: "|", count: group.span + 1))
                for k in 0..<group.span { starts[group.head + 1 + k] = end + 1 + k }
            }
            rowEnds.append(length)
            contentStarts.append(starts)
            if rowNumber + 1 < parsed.count {
                let line = lines[table.first + rowNumber]
                append(text.substring(with: NSRange(location: line.contentEnd, length: line.end - line.contentEnd)))
            }
        }

        let blockStart = headerLine.start
        let blockEnd = lines[table.last].contentEnd
        let old = text.substring(with: NSRange(location: blockStart, length: blockEnd - blockStart))
        guard output != old else { return nil }
        let delta = length - (blockEnd - blockStart)

        // Where a position of the old text is in the new one: in the same cell at the same offset of its text.
        func map(_ position: Int) -> Int {
            if position < blockStart { return position }
            if position > blockEnd { return position + delta }
            let rowNumber = (0..<parsed.count).last { lines[table.first + $0].start <= position } ?? 0
            let row = parsed[rowNumber]
            if startsWithSpan(row) {
                let line = lines[table.first + rowNumber]
                let offset = min(max(position - line.start, 0), line.contentEnd - line.start)
                return blockStart + rowStarts[rowNumber] + offset
            }
            let lineEnd = lines[table.first + rowNumber].contentEnd
            if position > lineEnd || row.isEmpty { return blockStart + rowEnds[rowNumber] }
            if position < row[0].rawStart { return blockStart + rowStarts[rowNumber] + indentLength }
            guard let k = row.firstIndex(where: { $0.rawStart <= position && position <= $0.rawEnd }) else {
                return blockStart + rowEnds[rowNumber]
            }
            let cell = row[k]
            let relative = min(max(position - cell.contentStart, 0), cell.contentEnd - cell.contentStart)
            return blockStart + contentStarts[rowNumber][k] + relative
        }
        let start = map(selection.location)
        let end = map(selection.location + selection.length)
        return TextEdit(
            range: NSRange(location: blockStart, length: blockEnd - blockStart), replacement: output,
            selection: NSRange(location: start, length: max(0, end - start)))
    }

    /// A row that starts with a colspan (`|| x |`) has no cell to join it to; it is kept as it is.
    private static func startsWithSpan(_ row: [Cell]) -> Bool { row.first?.isSpan == true }

    private static func columnWidths(_ parsed: [[Cell]], delimiterRow: Int) -> [Int] {
        var widths = [Int](repeating: 0, count: parsed.map(\.count).max() ?? 0)
        for (rowNumber, row) in parsed.enumerated() where !startsWithSpan(row) {
            if rowNumber == delimiterRow {
                for (j, cell) in row.enumerated() { widths[j] = max(widths[j], displayWidth(cell.text)) }
            } else {
                for group in groups(of: row) where group.span == 0 {
                    widths[group.head] = max(widths[group.head], displayWidth(row[group.head].text))
                }
            }
        }
        // A cell with a colspan has to fit in the columns it covers; the last of them grows when it does not.
        for (rowNumber, row) in parsed.enumerated() where rowNumber != delimiterRow && !startsWithSpan(row) {
            for group in groups(of: row) where group.span > 0 {
                let covered = group.head...(group.head + group.span)
                let available = covered.reduce(0) { $0 + widths[$1] } + 2 * group.span
                let needed = displayWidth(row[group.head].text)
                if needed > available { widths[group.head + group.span] += needed - available }
            }
        }
        return widths
    }

}
