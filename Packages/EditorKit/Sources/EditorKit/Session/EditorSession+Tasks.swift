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

    /// The start of the task on `line` of the text; `nil` when the line is no task, or is not `source` (the line
    /// the caller saw, without its line break) when one is given: a stale line fails instead of hitting a
    /// neighbour.
    private func taskStart(_ line: EditorLine, expecting source: String?) -> Int? {
        guard let buffer, line.value >= 0 else { return nil }
        let text = buffer.text as NSString
        guard let location = lineStart(line.value, in: text),
            EditorCommands.taskState(in: text, at: location) != nil
        else { return nil }
        if let source, text.substring(with: text.lineParts(at: location).content) != source { return nil }
        return location
    }

    /// Toggles the task on the 0-based line `line` of the text, like ⌘Enter does. Returns `false` when the
    /// line is no task, is not `source` when one is given, or no editor is attached.
    @discardableResult
    public func toggleTask(atLine line: EditorLine, expecting source: String? = nil) -> Bool {
        guard let buffer, let location = taskStart(line, expecting: source) else { return false }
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
    /// line is no task, is not `source` when one is given, is in that state already, or no editor is attached.
    @discardableResult
    public func setTask(atLine line: EditorLine, to state: TaskMarkerState, expecting source: String? = nil) -> Bool {
        guard let buffer, let location = taskStart(line, expecting: source),
            let current = EditorCommands.taskState(in: buffer.text as NSString, at: location), current != state
        else { return false }
        if state == .done, current == .open || current == .inProgress {
            return toggleTask(atLine: line, expecting: source)
        }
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
