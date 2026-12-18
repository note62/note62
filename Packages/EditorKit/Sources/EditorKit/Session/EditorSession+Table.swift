import Foundation

extension EditorSession {
    /// Align Table (docs/02, docs/03): pads the cells of the table at the caret so that the columns line up. One
    /// step of undo, the caret stays in its cell. Returns `false` when the caret is in no table or the table is
    /// aligned already.
    @discardableResult
    public func alignTable() -> Bool {
        guard let buffer else { return false }
        let text = buffer.text as NSString
        let selection = buffer.currentSelection() ?? NSRange(location: text.length, length: 0)
        guard let edit = TableAlign.edit(in: text, selection: selection) else { return false }
        buffer.applyCommand(edit)
        return true
    }

    /// The edit of a command for the table at the caret, `nil` when the caret is in no table (or the command does
    /// not apply to that row).
    private func tableEdit(_ compute: (NSString, NSRange) -> TextEdit?) -> TextEdit? {
        guard let buffer else { return nil }
        let text = buffer.text as NSString
        let selection = buffer.currentSelection() ?? NSRange(location: text.length, length: 0)
        guard TableRows.isTableLine(in: text, at: selection.location) else { return nil }
        return compute(text, selection)
    }

    /// Which row commands work at the caret now (empty outside a table): for the palette and the context menu.
    public func availableTableRowActions() -> [TableRowAction] {
        guard let buffer else { return [] }
        let text = buffer.text as NSString
        let selection = buffer.currentSelection() ?? NSRange(location: text.length, length: 0)
        guard TableRows.isTableLine(in: text, at: selection.location) else { return [] }
        return TableRowAction.allCases.filter { TableRows.edit($0, in: text, selection: selection) != nil }
    }

    /// Which column commands work at the caret now (empty outside a table): for the palette and the context menu.
    public func availableTableColumnActions() -> [TableColumnAction] {
        guard let buffer else { return [] }
        let text = buffer.text as NSString
        let selection = buffer.currentSelection() ?? NSRange(location: text.length, length: 0)
        guard TableRows.isTableLine(in: text, at: selection.location) else { return [] }
        return TableColumns.available(in: text, selection: selection)
    }

    /// Insert Column Left/Right, Delete Column, Move Column Left/Right (docs/03): one step of undo, the lines of
    /// the directive comment above the table move with the columns. Returns `false` when it does not apply.
    @discardableResult
    public func editTableColumn(_ action: TableColumnAction) -> Bool {
        guard let edit = tableEdit({ TableColumns.edit(action, in: $0, selection: $1) }) else { return false }
        buffer?.applyCommand(edit)
        return true
    }

    /// Insert Row Above, Insert Row Below, Delete Row (docs/03): one step of undo. Returns `false` when it does not
    /// apply at the caret.
    @discardableResult
    public func editTableRow(_ action: TableRowAction) -> Bool {
        guard let edit = tableEdit({ TableRows.edit(action, in: $0, selection: $1) }) else { return false }
        buffer?.applyCommand(edit)
        return true
    }
}
