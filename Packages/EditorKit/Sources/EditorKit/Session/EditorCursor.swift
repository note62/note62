import Foundation

/// The caret of an editor: the selection (UTF-16 units) and the 1-based line and column of its start.
public struct EditorCursor: Sendable, Equatable {
    public var selection: NSRange
    public var line: Int
    public var column: Int

    public init(selection: NSRange = NSRange(location: 0, length: 0), line: Int = 1, column: Int = 1) {
        self.selection = selection
        self.line = line
        self.column = column
    }
}

extension EditorSession {
    /// The platform calls this while the text storage processes an edit of the characters.
    func textStorageDidEdit(_ edited: NSRange, changeInLength delta: Int, in text: NSString) {
        lines.update(edited: edited, changeInLength: delta, in: text)
    }

    func updateCursor() {
        let location = min(max(selection.location, 0), lines.length)
        let line = lines.line(at: location)
        let next = EditorCursor(
            selection: selection, line: line + 1, column: location - lines.start(ofLine: line) + 1)
        guard next != cursor else { return }
        cursor = next
        onCursorChange?(next)
    }

    func textChanged() {
        // Without a view no storage reports its edits.
        if buffer == nil { lines = LineIndex(text as NSString) }
        updateCursor()
        onTextChange?()
    }
}
