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

    // MARK: Lines

    private struct Line {
        var start: Int
        var contentEnd: Int
        var end: Int
        var inFence = false
        var isCandidate = false
        var continuesRow = false

        /// The line is not Markdown of a table (a block of math found out after the line was scanned).
        mutating func exclude() {
            inFence = true
            isCandidate = false
            continuesRow = false
        }
    }

    private static let space: unichar = 0x20
    private static let tab: unichar = 0x09
    private static let pipe: unichar = 0x7C
    private static let backslash: unichar = 0x5C

    private static func scanLines(_ text: NSString) -> [Line] {
        var lines: [Line] = []
        var start = 0
        var fence: (marker: unichar, count: Int)?
        var inFrontmatter = false
        var mathStart: Int?
        var mathBlocks: [ClosedRange<Int>] = []
        let length = text.length
        while start <= length {
            var end = start
            while end < length, text.character(at: end) != 0x0A, text.character(at: end) != 0x0D { end += 1 }
            var next = end
            if next < length {
                let crlf = text.character(at: end) == 0x0D && next + 1 < length && text.character(at: next + 1) == 0x0A
                next += crlf ? 2 : 1
            }
            var line = Line(start: start, contentEnd: end, end: next)
            let range = NSRange(location: start, length: end - start)
            if inFrontmatter || (start == 0 && isFrontmatterBoundary(text, range, closing: false)) {
                // The metadata of the note (YAML) is no Markdown; an unclosed one lasts to the end, as in the parser.
                line.inFence = true
                inFrontmatter = start == 0 || !isFrontmatterBoundary(text, range, closing: true)
            } else if let open = fence {
                line.inFence = true
                if closesFence(text, range, open) { fence = nil }
            } else if let opening = mathStart {
                if hasDisplayMath(text, range, from: range.location) {
                    mathBlocks.append(opening...lines.count)
                    mathStart = nil
                }
            } else if let opened = opensFence(text, range) {
                line.inFence = true
                fence = opened
            } else if let at = displayMathStart(text, range) {
                // A `$$` block counts only when it is closed, so a stray `$$` does not hide the rest of the note.
                if hasDisplayMath(text, range, from: at + 2) {
                    mathBlocks.append(lines.count...lines.count)
                } else {
                    mathStart = lines.count
                }
            }
            line.isCandidate = !line.inFence && isCandidateLine(text, range)
            line.continuesRow = line.isCandidate && continuesRow(text, range)
            lines.append(line)
            if next >= length {
                // A text that ends with a line break has an empty line behind it, where the caret can be.
                if next > end { lines.append(Line(start: length, contentEnd: length, end: length)) }
                break
            }
            start = next
        }
        for block in mathBlocks {
            for index in block { lines[index].exclude() }
        }
        return lines
    }

    /// The offset of the `$$` that opens a display math block (at most three spaces before it).
    private static func displayMathStart(_ text: NSString, _ range: NSRange) -> Int? {
        let lead = indent(text, range)
        let at = range.location + lead
        guard lead <= 3, at + 2 <= range.location + range.length, text.character(at: at) == 0x24,
            text.character(at: at + 1) == 0x24
        else { return nil }
        return at
    }

    /// Whether `$$` is in the line at or after `from`.
    private static func hasDisplayMath(_ text: NSString, _ range: NSRange, from: Int) -> Bool {
        let end = range.location + range.length
        guard from + 2 <= end else { return false }
        return text.range(of: "$$", range: NSRange(location: from, length: end - from)).location != NSNotFound
    }

    /// `---` (opening), or `---` / `...` (closing), with only spaces after it; a BOM before the first one is allowed.
    private static func isFrontmatterBoundary(_ text: NSString, _ range: NSRange, closing: Bool) -> Bool {
        var at = range.location
        let end = range.location + range.length
        if !closing, at < end, text.character(at: at) == 0xFEFF { at += 1 }
        guard at + 3 <= end else { return false }
        let head = text.character(at: at)
        guard head == 0x2D || (closing && head == 0x2E) else { return false }
        guard text.character(at: at + 1) == head, text.character(at: at + 2) == head else { return false }
        return (at + 3..<end).allSatisfy { text.character(at: $0) == space }
    }

    private static func indent(_ text: NSString, _ range: NSRange) -> Int {
        var i = range.location
        while i < range.location + range.length, text.character(at: i) == space { i += 1 }
        return i - range.location
    }

    private static func opensFence(_ text: NSString, _ range: NSRange) -> (marker: unichar, count: Int)? {
        let lead = indent(text, range)
        guard lead <= 3 else { return nil }
        let at = range.location + lead
        let end = range.location + range.length
        guard at < end else { return nil }
        let marker = text.character(at: at)
        guard marker == 0x60 || marker == 0x7E else { return nil }
        var count = 0
        while at + count < end, text.character(at: at + count) == marker { count += 1 }
        return count >= 3 ? (marker, count) : nil
    }

    private static func closesFence(_ text: NSString, _ range: NSRange, _ open: (marker: unichar, count: Int)) -> Bool {
        let lead = indent(text, range)
        guard lead <= 3 else { return false }
        let end = range.location + range.length
        var at = range.location + lead
        var count = 0
        while at < end, text.character(at: at) == open.marker {
            count += 1
            at += 1
        }
        guard count >= open.count else { return false }
        while at < end {
            if !isBlank(text.character(at: at)) { return false }
            at += 1
        }
        return true
    }

    /// A line that can be a row of a table: indented by at most three spaces, with a pipe, and not the start of
    /// another block (a quote, a heading, a list item), which would end the table.
    private static func isCandidateLine(_ text: NSString, _ range: NSRange) -> Bool {
        let lead = indent(text, range)
        guard lead < range.length else { return false }
        let first = text.character(at: range.location + lead)
        guard lead <= 3, first != 0x3E, first != tab else { return false }
        guard !startsBlock(text, range, at: range.location + lead), !isCaption(text, range, at: range.location + lead)
        else { return false }
        return !pipes(in: text, range, from: range.location + lead).isEmpty
    }

    /// A heading (`#` to `######` and a space) or a list item (`-`, `*`, `+` or `1.` and a space).
    private static func startsBlock(_ text: NSString, _ range: NSRange, at start: Int) -> Bool {
        let end = range.location + range.length
        func unit(_ index: Int) -> unichar? { index < end ? text.character(at: index) : nil }
        func isGap(_ value: unichar?) -> Bool { value == nil || value == space || value == tab }
        var i = start
        while unit(i) == 0x23 { i += 1 }
        if i > start { return i - start <= 6 && isGap(unit(i)) }
        if let head = unit(start), head == 0x2D || head == 0x2A || head == 0x2B { return isGap(unit(start + 1)) }
        while let digit = unit(i), (0x30...0x39).contains(digit) { i += 1 }
        if i > start, i - start <= 9, let mark = unit(i), mark == 0x2E || mark == 0x29 { return isGap(unit(i + 1)) }
        return false
    }

    /// The caption of a MultiMarkdown table: the whole line is `[text]`, optionally followed by `[id]`.
    private static func isCaption(_ text: NSString, _ range: NSRange, at start: Int) -> Bool {
        var end = range.location + range.length
        while end > start, isBlank(text.character(at: end - 1)) { end -= 1 }
        guard end - start >= 2, text.character(at: start) == 0x5B, text.character(at: end - 1) == 0x5D else {
            return false
        }
        var i = start + 1
        while i < end, text.character(at: i) != 0x5D {
            i += text.character(at: i) == backslash ? 2 : 1
        }
        guard i < end else { return false }
        if i == end - 1 { return true }
        // `[text][id]`: what follows the first `]` is one more bracket pair with no `]` inside
        guard text.character(at: i + 1) == 0x5B else { return false }
        return !(i + 2..<end - 1).contains { text.character(at: $0) == 0x5D }
    }

    /// Whether the row goes on in the next line: the last character is a backslash (a multiline table row).
    private static func continuesRow(_ text: NSString, _ range: NSRange) -> Bool {
        var end = range.location + range.length
        while end > range.location, isBlank(text.character(at: end - 1)) { end -= 1 }
        return end > range.location && text.character(at: end - 1) == backslash
    }

    /// Offsets of the `|` that separate cells: not `\|` and not inside a code span (a run of backticks up to
    /// the next run of the same length), as the preview reads a row.
    private static func pipes(in text: NSString, _ range: NSRange, from: Int) -> [Int] {
        var result: [Int] = []
        var i = from
        let end = range.location + range.length
        func run(at index: Int) -> Int {
            var count = 0
            while index + count < end, text.character(at: index + count) == 0x60 { count += 1 }
            return count
        }
        while i < end {
            let unit = text.character(at: i)
            if unit == backslash {
                i += 2
            } else if unit == 0x60 {
                let opening = run(at: i)
                var scan = i + opening
                var closing: Int?
                while scan < end {
                    if text.character(at: scan) == 0x60 {
                        let length = run(at: scan)
                        if length == opening {
                            closing = scan + length
                            break
                        }
                        scan += length
                    } else {
                        scan += 1
                    }
                }
                i = closing ?? i + opening
            } else {
                if unit == pipe { result.append(i) }
                i += 1
            }
        }
        return result
    }

    private static func lineIndex(of location: Int, in lines: [Line]) -> Int? {
        guard !lines.isEmpty else { return nil }
        var low = 0
        var high = lines.count - 1
        while low < high {
            let mid = (low + high + 1) / 2
            if lines[mid].start <= location { low = mid } else { high = mid - 1 }
        }
        return low
    }

    // MARK: Cells

    private struct Cell {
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
    private static func cells(of line: Line, in text: NSString) -> [Cell] {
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

    private static func isBlank(_ unit: unichar) -> Bool { unit == space || unit == tab }

    private enum Side { case left, right, center }

    /// The alignments of a delimiter row, `nil` when a cell is not `:?-+:?`.
    private static func alignments(of cells: [Cell]) -> [Side]? {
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

    private static func columnWidths(_ parsed: [[Cell]], delimiterRow: Int) -> [Int] {
        var widths = [Int](repeating: 0, count: parsed.map(\.count).max() ?? 0)
        for (rowNumber, row) in parsed.enumerated() {
            if rowNumber == delimiterRow {
                for (j, cell) in row.enumerated() { widths[j] = max(widths[j], displayWidth(cell.text)) }
            } else {
                for group in groups(of: row) where group.span == 0 {
                    widths[group.head] = max(widths[group.head], displayWidth(row[group.head].text))
                }
            }
        }
        // A cell with a colspan has to fit in the columns it covers; the last of them grows when it does not.
        for (rowNumber, row) in parsed.enumerated() where rowNumber != delimiterRow {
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
