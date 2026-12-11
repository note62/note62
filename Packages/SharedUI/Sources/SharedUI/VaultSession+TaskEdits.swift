import EditorKit
import Foundation
import TasksKit
import VaultKit
import ViewsKit

extension VaultSession {
    /// Changes the task on a line of a note, from a view (docs/07, "Pohledy"). The change is made on the line the
    /// view saw (`source`); when the note changed meanwhile and the line cannot be found again unambiguously,
    /// nothing is written. The open note changes in its editor (one edit that can be undone, saved as usual, so its
    /// unsaved changes are kept), any other note is written through ``ViewEditor``. A locked note is never
    /// written. Returns whether anything changed.
    /// - Throws: ``ViewEditError``, or a `VaultError`.
    @discardableResult
    public func editTask(inNote path: String, line: Int, source: String, change: TaskChange) throws -> Bool {
        guard !isLockedPath(path) else { throw ViewEditError.taskNotFound(path: path, line: line) }
        let edit = ViewEdit.updateTask(notePath: path, line: line, expectedSource: source, change: change)
        if let open = openNote, VaultPath.normalized(open.path) == VaultPath.normalized(path) {
            let updated = try ViewEditor.apply(edit, to: open.editor.text)
            if updated == open.editor.text { return false }
            if open.editor.applyTextChange(to: updated) { return true }
        }
        return try ViewEditor(vault: vault).apply(edit)
    }
}
