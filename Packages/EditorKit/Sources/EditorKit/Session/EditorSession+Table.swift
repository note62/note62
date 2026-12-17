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
}
