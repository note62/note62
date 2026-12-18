import Foundation

/// What a command does with the column of a table at the caret (docs/03, „Tabulky“).
public enum TableColumnAction: Sendable, Equatable, CaseIterable {
    case insertLeft
    case insertRight
    case delete
    case moveLeft
    case moveRight
}

/// Insert a column left or right of the one with the caret, delete it, move it one place left or right. Every
/// command is one `TextEdit` (one ⌘Z) that changes the cells of every row and the lines of the directive comment
/// `<!-- table` above the table (docs/22), so they stay with their columns. The table is not aligned.
///
/// The commands are pure functions over the text: they tokenize only when they run (or when the palette and the
/// menu ask what is available), never while typing.
enum TableColumns {
    /// A change of the text in the coordinates of the old one.
    private struct Change {
        var range: NSRange
        var replacement: String
    }

    // MARK: Entry points

    /// The commands that apply at `selection`.
    static func available(in text: NSString, selection: NSRange) -> [TableColumnAction] {
        guard TableRows.sameLine(selection, in: text),
            let table = TableRows.locate(in: text, caret: selection.location), !hasMergedCells(table)
        else { return [] }
        let column = caretColumn(in: table, selection: selection)
        return TableColumnAction.allCases.filter { isAvailable($0, column: column, columns: table.columnCount) }
    }

    /// The edit of `action` at `selection`, `nil` when it does not apply there: no table, a selection over more
    /// lines, a table with merged cells (`||`, `^^`), the last column for „delete“, the edge for „move“.
    static func edit(_ action: TableColumnAction, in text: NSString, selection: NSRange) -> TextEdit? {
        guard TableRows.sameLine(selection, in: text),
            let table = TableRows.locate(in: text, caret: selection.location), !hasMergedCells(table)
        else { return nil }
        let column = caretColumn(in: table, selection: selection)
        guard isAvailable(action, column: column, columns: table.columnCount) else { return nil }
        var changes: [Change] = []
        var target = column
        switch action {
        case .insertLeft, .insertRight:
            let index = action == .insertLeft ? column : column + 1
            changes = table.rows.enumerated().compactMap { offset, row in
                insertion(at: index, in: row, isDelimiter: offset == table.delimiter, text: text)
            }
            target = index
        case .delete:
            changes = table.rows.compactMap { removal(of: column, in: $0, text: text) }
            target = min(column, table.columnCount - 2)
        case .moveLeft, .moveRight:
            let other = action == .moveLeft ? column - 1 : column + 1
            changes = table.rows.compactMap { swap(column, other, in: $0, text: text) }
            target = other
        }
        let directives = directiveChanges(for: action, column: column, table: table, in: text)
        let caretRow = action == .insertLeft || action == .insertRight ? table.rows[0] : table.rows[table.caret]
        return assemble(changes + directives, in: text, caretLine: caretRow.line.location, column: target)
    }

    /// The edit of a key: for the keys the context says it is a table, for a plain line (a table the tokenizer does
    /// not know) the tokenizer and `TableAlign` have to agree, so code and comments stay what they are.
    static func keyEdit(
        _ action: TableColumnAction, in text: NSString, selection: NSRange, kind: LineKind
    ) -> TextEdit? {
        guard kind == .table || kind == .plain, let edit = edit(action, in: text, selection: selection),
            TableRows.isTableLine(in: text, at: selection.location, kind: kind)
        else { return nil }
        return edit
    }

    private static func isAvailable(_ action: TableColumnAction, column: Int, columns: Int) -> Bool {
        switch action {
        case .insertLeft, .insertRight: true
        case .delete: columns > 1
        case .moveLeft: column > 0
        case .moveRight: column < columns - 1
        }
    }

    /// Merged cells: a colspan `||` or a rowspan `^^`. A column that moved or went away would break the merge.
    private static func hasMergedCells(_ table: TableRows.Table) -> Bool {
        table.rows.contains { row in row.cells.contains { $0.isSpan || $0.text == "^^" } }
    }

    /// The column of the caret, for a row with more cells than the table has columns the last column.
    private static func caretColumn(in table: TableRows.Table, selection: NSRange) -> Int {
        let row = table.rows[table.caret]
        return min(TableRows.cellIndex(at: selection.location, in: row), table.columnCount - 1)
    }

    // MARK: Cells

    /// An empty cell, or one with `content`, between two pipes.
    private static func cellText(_ content: String) -> String { content.isEmpty ? " " : " " + content + " " }

    /// The new cell at `index` of `row`; `nil` for a row that is shorter than that (its missing cells stay missing).
    private static func insertion(at index: Int, in row: TableRows.Row, isDelimiter: Bool, text: NSString) -> Change? {
        guard !row.cells.isEmpty, index <= row.cells.count else { return nil }
        let cell = cellText(isDelimiter ? "---" : "")
        if index < row.cells.count {
            let next = row.cells[index]
            if hasPipe(before: next, in: row, text: text) {
                return Change(range: NSRange(location: next.rawStart, length: 0), replacement: cell + "|")
            }
            // The first cell of a row without the leading pipe: the row gets one, or an empty cell would be lost.
            return Change(range: NSRange(location: next.rawStart, length: 0), replacement: "|" + cell + "| ")
        }
        let last = row.cells[row.cells.count - 1]
        if last.rawEnd < row.end {
            return Change(range: NSRange(location: last.rawEnd + 1, length: 0), replacement: cell + "|")
        }
        return Change(range: NSRange(location: last.rawEnd, length: 0), replacement: " |" + cell + "|")
    }

    /// The removal of cell `index` together with one of its pipes; `nil` for a row without it or with no other cell.
    private static func removal(of index: Int, in row: TableRows.Row, text: NSString) -> Change? {
        guard row.cells.count > 1, index < row.cells.count else { return nil }
        let cell = row.cells[index]
        let outerPipeBefore = hasPipe(before: row.cells[0], in: row, text: text)
        let outerPipes = outerPipeBefore || row.cells[row.cells.count - 1].rawEnd < row.end
        if row.cells.count == 2, !outerPipes {
            // The pipe between the two cells stays, or what is left would be no row of a table.
            return Change(range: NSRange(location: cell.rawStart, length: cell.rawEnd - cell.rawStart), replacement: "")
        }
        // A pipe stays when the cell next to the removed one is empty and would be the edge of a row without the
        // outer pipe there: an empty cell at the edge is not read as a cell.
        let isEmpty = { (other: TableAlign.Cell) in other.contentStart == other.contentEnd }
        let exposesEmptyFirst =
            index == 0 && !outerPipeBefore && (isEmpty(row.cells[1]) || startsBlock(row.cells[1].text))
        let exposesEmptyLast =
            index == row.cells.count - 1 && cell.rawEnd == row.end
            && (isEmpty(row.cells[index - 1]) || row.cells[index - 1].text.hasSuffix("\\"))
        if exposesEmptyFirst || exposesEmptyLast {
            return Change(range: NSRange(location: cell.rawStart, length: cell.rawEnd - cell.rawStart), replacement: "")
        }
        if hasPipe(before: cell, in: row, text: text) {
            let start = cell.rawStart - 1
            return Change(range: NSRange(location: start, length: cell.rawEnd - start), replacement: "")
        }
        // The first cell of a row without the leading pipe: its pipe after it goes.
        return Change(
            range: NSRange(location: cell.rawStart, length: cell.rawEnd + 1 - cell.rawStart), replacement: "")
    }

    /// The swap of the cells `first` and `second` (neighbours); the spaces around each cell stay where they are.
    private static func swap(_ first: Int, _ second: Int, in row: TableRows.Row, text: NSString) -> Change? {
        let low = min(first, second)
        guard low + 1 < row.cells.count else { return nil }
        let left = row.cells[low]
        let right = row.cells[low + 1]
        let between = text.substring(with: NSRange(location: left.rawEnd, length: right.rawStart - left.rawEnd))
        let range = NSRange(location: left.rawStart, length: right.rawEnd - left.rawStart)
        var replacement =
            raw(of: left, holding: right.text, in: text) + between + raw(of: right, holding: left.text, in: text)
        // An empty cell at an edge of a row without the outer pipe there would be lost: the row gets the pipe.
        let firstNeedsPipe = right.text.isEmpty || startsBlock(right.text)
        if low == 0, !hasPipe(before: left, in: row, text: text), firstNeedsPipe { replacement = "|" + replacement }
        if low + 2 == row.cells.count, right.rawEnd == row.end, left.text.isEmpty || left.text.hasSuffix("\\") {
            replacement += "|"
        }
        return Change(range: range, replacement: replacement)
    }

    /// What stands between the pipes of `cell` when it holds `value` instead: the spaces around it stay. An empty
    /// cell keeps at least one space (nothing between two pipes is a colspan), an empty cell that gets a text gets
    /// a space on both sides.
    private static func raw(of cell: TableAlign.Cell, holding value: String, in text: NSString) -> String {
        let whole = text.substring(with: NSRange(location: cell.rawStart, length: cell.rawEnd - cell.rawStart))
        if cell.contentStart == cell.contentEnd { return value.isEmpty ? whole : " " + value + " " }
        let lead = text.substring(with: NSRange(location: cell.rawStart, length: cell.contentStart - cell.rawStart))
        let trail = text.substring(with: NSRange(location: cell.contentEnd, length: cell.rawEnd - cell.contentEnd))
        // A backslash right before the pipe would escape it.
        let safeTrail = value.hasSuffix("\\") && trail.isEmpty ? " " : trail
        return value.isEmpty && lead.isEmpty && trail.isEmpty ? " " : lead + value + safeTrail
    }

    /// Whether a row that starts with `text` (and no leading pipe) would be taken for another block: a heading, a
    /// quote, a list item, a fence, math, a comment, a caption. Then the row gets a leading pipe.
    private static func startsBlock(_ text: String) -> Bool {
        let prefixes = ["#", ">", "```", "~~~", "$$", "%%", "<", "[", "- ", "+ ", "* "]
        if prefixes.contains(where: text.hasPrefix) { return true }
        let digits = text.prefix { $0.isASCII && $0.isNumber }
        let rest = text.dropFirst(digits.count)
        return !digits.isEmpty && (rest.hasPrefix(". ") || rest.hasPrefix(") "))
    }

    private static func hasPipe(before cell: TableAlign.Cell, in row: TableRows.Row, text: NSString) -> Bool {
        cell.rawStart > row.line.location && text.character(at: cell.rawStart - 1) == 0x7C
    }

    // MARK: The directive comment

    /// The changes of the lines of the comment `<!-- table` above the table: one line per column from the left;
    /// lines at the end may be missing (docs/22), so a change that only touches missing lines adds nothing.
    private static func directiveChanges(
        for action: TableColumnAction, column: Int, table: TableRows.Table, in text: NSString
    ) -> [Change] {
        guard let block = directiveBlock(of: table, in: text), let last = block.lines.last else { return [] }
        let lines = block.lines
        func full(_ line: TableDirectiveBlock.Line) -> NSRange { text.lineParts(at: line.range.location).full }
        func prefix(_ line: TableDirectiveBlock.Line) -> String {
            let start = full(line).location
            return text.substring(with: NSRange(location: start, length: line.range.location - start))
        }
        func terminator(_ line: TableDirectiveBlock.Line) -> String {
            let end = NSMaxRange(line.range)
            return text.substring(with: NSRange(location: end, length: NSMaxRange(full(line)) - end))
        }
        switch action {
        case .insertLeft, .insertRight:
            let index = action == .insertLeft ? column : column + 1
            guard index < lines.count else { return [] }
            let line = lines[index]
            return [
                Change(
                    range: NSRange(location: full(line).location, length: 0),
                    replacement: prefix(line) + "-" + terminator(line))
            ]
        case .delete:
            return column < lines.count ? [Change(range: full(lines[column]), replacement: "")] : []
        case .moveLeft, .moveRight:
            let other = action == .moveLeft ? column - 1 : column + 1
            let contents = lines.map { text.substring(with: $0.range) }
            let size = max(lines.count, max(column, other) + 1)
            var moved = contents + Array(repeating: "-", count: size - lines.count)
            moved.swapAt(column, other)
            var changes = lines.indices.filter { moved[$0] != contents[$0] }.map {
                Change(range: lines[$0].range, replacement: moved[$0])
            }
            if let needed = moved.indices.last(where: { $0 >= lines.count && moved[$0] != "-" }) {
                let added = (lines.count...needed).map { prefix(last) + moved[$0] + terminator(last) }
                changes.append(
                    Change(range: NSRange(location: NSMaxRange(full(last)), length: 0), replacement: added.joined()))
            }
            return changes
        }
    }

    /// The comment right above the table, `nil` when there is none (or it does not work: no table under it).
    private static func directiveBlock(of table: TableRows.Table, in text: NSString) -> TableDirectiveBlock? {
        let end = NSMaxRange(table.rows[table.delimiter].line)
        return TableDirectiveBlock.blocks(in: text, overlapping: table.rows[0].line).first {
            $0.isActive && NSMaxRange($0.range) == end
        }
    }

    // MARK: Assembling

    /// One edit from the changes: the span from the first to the last of them, with the caret in `column` of the
    /// row that starts at `caretLine` of the old text.
    private static func assemble(_ changes: [Change], in text: NSString, caretLine: Int, column: Int) -> TextEdit? {
        guard let first = changes.map(\.range.location).min() else { return nil }
        let result = NSMutableString(string: text as String)
        for change in changes.sorted(by: { $0.range.location > $1.range.location }) {
            result.replaceCharacters(in: change.range, with: change.replacement)
        }
        let lastEnd = changes.map { NSMaxRange($0.range) }.max() ?? first
        let replacement = result.substring(
            with: NSRange(location: first, length: result.length - (text.length - lastEnd) - first))
        let shift = changes.filter { $0.range.location < caretLine }.reduce(0) {
            $0 + ($1.replacement as NSString).length - $1.range.length
        }
        let line = caretLine + shift
        let caretRow = TableRows.row(in: result, at: line)
        let caret = caretRow.map { TableRows.caretPosition(inColumn: column, of: $0) } ?? line
        return TextEdit(
            range: NSRange(location: first, length: lastEnd - first), replacement: replacement,
            selection: NSRange(location: caret, length: 0))
    }
}
