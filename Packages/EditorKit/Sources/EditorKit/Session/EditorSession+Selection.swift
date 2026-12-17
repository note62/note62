import Foundation

extension EditorSession {
    /// The selected text of the editor with its range; `nil` when nothing (or only white space) is selected.
    public func selectedText() -> (range: NSRange, text: String)? {
        guard let buffer, let range = buffer.currentSelection(), range.length > 0 else { return nil }
        let text = buffer.text as NSString
        guard NSMaxRange(range) <= text.length else { return nil }
        let selected = text.substring(with: range)
        return selected.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : (range, selected)
    }

    /// Removes `range` as one step of undo, but only while it still holds `expected` (the text may have been typed in
    /// since it was read). Returns whether it was removed.
    @discardableResult
    public func removeText(in range: NSRange, expecting expected: String) -> Bool {
        guard let buffer else { return false }
        let text = buffer.text as NSString
        guard NSMaxRange(range) <= text.length, text.substring(with: range) == expected else { return false }
        buffer.applyCommand(
            TextEdit(range: range, replacement: "", selection: NSRange(location: range.location, length: 0)))
        return true
    }
}
