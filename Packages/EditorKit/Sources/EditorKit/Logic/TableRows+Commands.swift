import Foundation

/// Insert row above, insert row below, delete row. Every command is one `TextEdit`, so one ⌘Z. The table is not aligned: a new row is `| | |` and the others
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

    private static func verified(_ edit: TextEdit?, _ kind: LineKind, _ text: NSString, _ at: NSRange) -> TextEdit? {
        guard let edit, isTableLine(in: text, at: at.location) else { return nil }
        return edit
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

    private static func sameLine(_ selection: NSRange, in text: NSString) -> Bool {
        let line = text.lineParts(at: selection.location)
        return selection.location + selection.length <= line.content.location + line.content.length
    }
}
