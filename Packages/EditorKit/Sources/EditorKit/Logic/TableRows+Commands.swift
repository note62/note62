import Foundation

/// Insert row above, insert row below, delete row, and the quick typing of a table (Enter and Tab at its end).
/// Every command is one `TextEdit`, so one ⌘Z. The table is not aligned: a new row is `| | |` and the others
/// stay as they are.
extension TableRows {
    /// The edit of `action` at `selection`, `nil` when it does not apply there: no table, a selection over more
    /// lines, the header for „above“ and any row but one of the body for „delete“. A new row goes below the
    /// delimiter row when the caret is in the header.
    static func edit(_ action: TableRowAction, in text: NSString, selection: NSRange) -> TextEdit? {
        guard sameLine(selection, in: text), let table = locate(in: text, caret: selection.location) else {
            return nil
        }
        switch action {
        case .insertAbove:
            guard table.isCaretInBody else { return nil }
            return insert(above: table.rows[table.caret], of: table, in: text)
        case .insertBelow:
            return insert(below: table.rows[max(table.caret, table.delimiter)], of: table, in: text)
        case .delete:
            guard table.isCaretInBody else { return nil }
            return delete(table, selection: selection, in: text)
        }
    }

    /// The edit of a key: for the keys the context says it is a table, for a plain line (a table the tokenizer does
    /// not know) the tokenizer and `TableAlign` have to agree, so code and comments stay what they are.
    static func keyEdit(_ action: TableRowAction, in text: NSString, selection: NSRange, kind: LineKind) -> TextEdit? {
        guard kind == .table || kind == .plain else { return nil }
        return verified(edit(action, in: text, selection: selection), kind, text, selection)
    }

    /// Enter: only where the tokens of the editor say the caret line is the last row of a table.
    static func enterKey(in text: NSString, selection: NSRange, context: EditorContext) -> TextEdit? {
        guard context.lineKind == .table, context.isLastTableLine else { return nil }
        return enter(in: text, selection: selection)
    }

    private static func verified(_ edit: TextEdit?, _ kind: LineKind, _ text: NSString, _ at: NSRange) -> TextEdit? {
        guard let edit, isTableLine(in: text, at: at.location) else { return nil }
        return edit
    }

    /// Enter at the end of the last row: a new row below it, or, when the row is empty, no row and the caret
    /// under the table (as Enter on an empty item ends a list). `nil` when the caret is elsewhere.
    static func enter(in text: NSString, selection: NSRange) -> TextEdit? {
        guard selection.length == 0, let table = locate(in: text, caret: selection.location),
            table.caret == table.rows.count - 1, table.caret >= table.delimiter
        else { return nil }
        let row = table.rows[table.caret]
        // An empty last row ends the table wherever the caret is in it (a new row has the caret in its first cell).
        if table.isCaretInBody, row.cells.allSatisfy({ $0.text.isEmpty }) { return leave(row, in: text) }
        guard isAtEnd(selection.location, of: row, in: text) else { return nil }
        return insert(below: row, of: table, in: text)
    }

    /// Tab in the last cell of the table: a new row below, the caret in its first cell. `nil` when the caret is
    /// not in the last row.
    static func append(in text: NSString, selection: NSRange) -> TextEdit? {
        guard sameLine(selection, in: text), let table = locate(in: text, caret: selection.location),
            table.caret == table.rows.count - 1
        else { return nil }
        return insert(below: table.rows[table.caret], of: table, in: text)
    }

    /// The empty last row goes and a blank line is left in its place, so the next line is no row of the table
    /// (text with a pipe in it would join it otherwise); the caret is on the line under the blank one.
    private static func leave(_ row: Row, in text: NSString) -> TextEdit {
        let line = text.substring(with: row.line)
        let keep = (line as NSString).substring(to: quotePrefixLength(of: line))
        let next = row.full.location + row.full.length
        let blankBelow =
            row.full.length > row.line.length && (next == text.length || text.lineParts(at: next).content.length == 0)
        if keep.isEmpty, blankBelow {
            // The blank line is there already: the caret goes to it.
            return TextEdit(
                range: row.line, replacement: "", selection: NSRange(location: next - row.line.length, length: 0))
        }
        let separator = terminator(of: row, in: text)
        let caret = row.line.location + (keep as NSString).length * 2 + (separator as NSString).length
        return TextEdit(
            range: row.line, replacement: keep + separator + keep, selection: NSRange(location: caret, length: 0))
    }

    // MARK: Inserting

    private static func insert(above row: Row, of table: Table, in text: NSString) -> TextEdit {
        let prefix = continuationPrefix(of: row, in: text)
        let body = prefix + emptyRow(columns: table.columnCount)
        return TextEdit(
            range: NSRange(location: row.line.location, length: 0), replacement: body + terminator(of: row, in: text),
            selection: NSRange(location: row.line.location + (prefix as NSString).length + 2, length: 0))
    }

    private static func insert(below row: Row, of table: Table, in text: NSString) -> TextEdit {
        let prefix = continuationPrefix(of: row, in: text)
        let separator = terminator(of: row, in: text)
        let line = separator + prefix + emptyRow(columns: table.columnCount)
        let caret = row.end + (separator as NSString).length + (prefix as NSString).length + 2
        return TextEdit(
            range: NSRange(location: row.end, length: 0), replacement: line,
            selection: NSRange(location: caret, length: 0))
    }

    // MARK: Deleting

    private static func delete(_ table: Table, selection: NSRange, in text: NSString) -> TextEdit {
        let row = table.rows[table.caret]
        let column = cellIndex(at: selection.location, in: row)
        var range = row.full
        if row.full.length == row.line.length {
            // The last line of the note has no line break: the one before it goes instead.
            let previous = table.rows[table.caret - 1]
            range = NSRange(location: previous.end, length: row.end - previous.end)
        }
        let caret: Int
        if table.caret + 1 < table.rows.count {
            caret = caretPosition(inColumn: column, of: table.rows[table.caret + 1]) - range.length
        } else {
            // The caret stays in the same column one row up (the header when the body is empty now).
            let up = table.caret - 1 == table.delimiter ? table.delimiter - 1 : table.caret - 1
            caret = caretPosition(inColumn: column, of: table.rows[up])
        }
        return TextEdit(range: range, replacement: "", selection: NSRange(location: caret, length: 0))
    }

    // MARK: Helpers

    static func sameLine(_ selection: NSRange, in text: NSString) -> Bool {
        let line = text.lineParts(at: selection.location)
        return selection.location + selection.length <= line.content.location + line.content.length
    }

    /// Whether only spaces are between `location` and the end of the row.
    private static func isAtEnd(_ location: Int, of row: Row, in text: NSString) -> Bool {
        guard location >= row.start, location <= row.end else { return false }
        return (location..<row.end).allSatisfy { TableAlign.isBlank(text.character(at: $0)) }
    }

    /// How many characters at the start of a line are quote markers (`> `) and the spaces around them.
    private static func quotePrefixLength(of line: String) -> Int {
        let units = Array(line.utf16)
        var index = 0
        var keep = 0
        while true {
            var cursor = index
            while cursor < units.count, units[cursor] == 0x20 || units[cursor] == 0x09 { cursor += 1 }
            guard cursor < units.count, units[cursor] == 0x3E else { break }
            cursor += 1
            if cursor < units.count, units[cursor] == 0x20 { cursor += 1 }
            index = cursor
            keep = cursor
        }
        return keep
    }
}
