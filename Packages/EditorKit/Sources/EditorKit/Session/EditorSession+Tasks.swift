import Foundation
import MarkdownKit

extension EditorSession {
    /// The offset of the start of the 0-based `line`, or `nil` when the text has fewer lines.
    private func lineStart(_ line: Int, in text: NSString) -> Int? {
        var location = 0
        for _ in 0..<line {
            let parts = text.lineParts(at: location)
            guard parts.full.upperBound < text.length else { return nil }
            location = parts.full.upperBound
        }
        return location
    }

    /// Toggles the task on the 0-based line `line` of the text, like ⌘Enter does. Returns `false` when the
    /// line is no task or no editor is attached.
    @discardableResult
    public func toggleTask(atLine line: Int) -> Bool {
        guard let buffer, line >= 0, let location = lineStart(line, in: buffer.text as NSString) else { return false }
        let selection = NSRange(location: location, length: 0)
        guard
            let edit = EditorCommands.edit(
                .toggleTask, in: buffer.text as NSString, selection: selection,
                context: EditorContext(lineKind: .plain)),
            edit.replacement != "" || edit.range.length > 0
        else { return false }
        buffer.applyAppEdit(edit)
        return true
    }

    /// Sets the task on the 0-based line `line` to `state` (a choice from the menu of the preview). A task that
    /// is open or in progress becomes done the way a click on its circle makes it (a recurring task gets its
    /// next occurrence); the other changes only the marker, and `done:` goes or comes. Returns `false` when the
    /// line is no task, is in that state already, or no editor is attached.
    @discardableResult
    public func setTask(atLine line: Int, to state: TaskMarkerState) -> Bool {
        guard let buffer, line >= 0, let location = lineStart(line, in: buffer.text as NSString),
            let current = EditorCommands.taskState(in: buffer.text as NSString, at: location), current != state
        else { return false }
        if state == .done, current == .open || current == .inProgress { return toggleTask(atLine: line) }
        guard
            let edit = EditorCommands.edit(
                .setTask(state), in: buffer.text as NSString, selection: NSRange(location: location, length: 0),
                context: EditorContext(lineKind: .plain))
        else { return false }
        buffer.applyAppEdit(edit)
        return true
    }

    /// The same for a change the app makes on its own (Format JSON, #832): it also lands while the editor is only
    /// covered by the preview (the buffer takes it as an app edit), never in a note that is read-only for real.
    @discardableResult
    public func applyAppTextChange(to updated: String) -> Bool { replaceText(with: updated, byApp: true) }
}
