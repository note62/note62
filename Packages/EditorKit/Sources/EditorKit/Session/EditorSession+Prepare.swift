import Foundation

/// What the app adds to the text of the file before the editor shows it (``EditorSession/prepare``).
extension EditorSession {
    /// Prepares the text of the file again (``prepare`` changed its answer): only while nothing is unsaved, written or
    /// in question, so no edit of the user is touched. Before the first edit the buffer takes the change as a change
    /// from disk (nothing to undo is lost, the first save writes it). After an edit it is an edit of the app of its own,
    /// a separate step of undo that the autosave writes: replacing the text as from disk would drop the undo history.
    /// A text that undo or redo made stays as it is (the rule of ``repairForSave()``). Returns `false` when the note was
    /// unsaved, being written or in conflict: the caller tries again after the save.
    @discardableResult
    public func prepareAgain() -> Bool {
        guard !isDirty, conflict == nil, inFlight == nil else { return false }
        let target = prepared(baseline)
        if revision > 0 {
            if !lastEditUndid { _ = replaceText(with: target, byApp: true) }
            return true
        }
        guard let buffer else {
            if currentText != target {
                detachedText = target
                onTextChange?()
            }
            return true
        }
        guard let diff = TextDiff.between(buffer.text, target) else { return true }
        buffer.replace(diff.range, with: diff.replacement)
        onTextChange?()
        return true
    }

    /// `text` with what ``prepare`` adds (the text itself without it).
    public func prepared(_ text: String) -> String { prepare?(text) ?? text }

    /// Gives the text that is about to be saved what ``prepare`` adds (a stable ID the user deleted, made invalid or
    /// pasted from another note, docs/02), so the disk and the editor get the same text. It is an edit of the app of its
    /// own, a separate step of undo. A text that undo or redo made is saved as it is: otherwise ⌘Z of the repair would be
    /// undone again by the save that follows it (a ⌘Z that seems to do nothing, redo lost); the next real edit repairs
    /// it.
    public func repairForSave() {
        guard prepare != nil, isDirty, !lastEditUndid, conflict == nil else { return }
        let target = prepared(currentText)
        if target != currentText { _ = replaceText(with: target, byApp: true) }
    }

    /// Where the editor text differs from the file by what ``prepare`` adds: the 0-based line where the change starts
    /// in the file, and the line breaks it removes and adds. Nil when there is no such change, or the editor does not
    /// show it (its text lacks what ``prepare`` would add, after an undo).
    func preparedRegion() -> PreparedRegion? {
        guard prepare != nil else { return nil }
        let current = currentText
        guard prepared(current) == current else { return nil }
        let disk = baseline
        guard let diff = TextDiff.between(disk, prepared(disk)) else { return nil }
        let text = disk as NSString
        return PreparedRegion(
            line: Self.lineBreaks(in: text.substring(to: diff.range.location)),
            removed: Self.lineBreaks(in: text.substring(with: diff.range)),
            added: Self.lineBreaks(in: diff.replacement))
    }

    /// The line breaks of `text`: `\n`, `\r\n` and a lone `\r`, as the lines of the index are counted.
    static func lineBreaks(in text: String) -> Int {
        text.reduce(0) { $1 == "\n" || $1 == "\r\n" || $1 == "\r" ? $0 + 1 : $0 }
    }
}

/// Where the editor text differs from the file by what ``EditorSession/prepare`` adds: the 0-based line where the
/// change starts in the file, and the line breaks it removes and adds.
struct PreparedRegion: Equatable {
    let line: Int
    let removed: Int
    let added: Int
}
