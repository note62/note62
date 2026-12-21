import EditorKit
import Foundation
import TasksKit
import VaultKit
import ViewsKit

extension VaultSession {
    /// Changes the task on a line of a note, from a view (docs/07, "Pohledy"). The change is made on the line the
    /// view saw (`source`); when the note changed meanwhile and the line cannot be found again unambiguously,
    /// nothing is written. The open note changes in its editor (one edit that can be undone, saved as usual, so its
    /// unsaved changes are kept; so does a note closed with a failed write), any other note is written through ``ViewEditor``. A locked note is never
    /// written. Returns whether anything changed.
    /// - Throws: ``ViewEditError``, or a `VaultError`.
    @discardableResult
    public func editTask(inNote path: String, line: NoteLine, source: String, change: TaskChange) throws -> Bool {
        guard !isLockedPath(path) else { throw ViewEditError.taskNotFound(path: path, line: line.rawValue) }
        // A note that is being encrypted is replaced by its locked file: an edit written now would be deleted with the
        // plain file without being in the encrypted copy.
        guard !isHeldByMove(path) else {
            throw ViewEditError.noteBeingLocked(path: path)
        }
        let edit = { (line: Int) in
            ViewEdit.updateTask(notePath: path, line: line, expectedSource: source, change: change)
        }
        // A note closed with a failed write keeps its editor and retries; it holds the newest text, so the change
        // goes through it too (a direct write would be overwritten by the retry). Its lines are those of its text.
        if let open = editor(holding: path) {
            let updated = try ViewEditor.apply(edit(open.editor.editorLine(line).value), to: open.editor.text)
            if updated == open.editor.text { return false }
            if open.editor.applyTextChange(to: updated) { return true }
        }
        return try ViewEditor(vault: vault).apply(edit(line.rawValue))
    }

    /// Where `line` of the index or the file is in the text of the note as ``currentText(ofNote:)`` has it.
    func currentLine(_ line: DiskLine, ofNote path: String) -> NoteLine {
        guard let open = editor(holding: path) else { return .disk(line) }
        return .editor(open.editor.editorLine(line))
    }

    /// The editor that holds the newest text of the note: the open note, or one kept after a failed write.
    private func editor(holding path: String) -> OpenNote? {
        let key = VaultPath.normalized(path)
        return ([openNote] + unsavedClosedNotes.map(Optional.some)).compactMap { $0 }
            .first { VaultPath.normalized($0.path) == key }
    }

    /// Whether the note still holds a task with exactly this source line, as the editor or the file has it now.
    /// A note that cannot be read counts as holding it (nothing says the task changed). Identical lines cannot
    /// be told apart: while any of them is there the task counts as held (the view then hides the row, and the
    /// index shows the truth after its next pass).
    func noteHoldsTask(inNote path: String, source: String) -> Bool {
        guard let text = currentText(ofNote: path) else { return true }
        return TaskItem.parseAll(in: text).contains { $0.source == source }
    }

    /// The text of the note as the editor (the open note, or one kept after a failed write) or the file has it now;
    /// nil when it cannot be read.
    func currentText(ofNote path: String) -> String? {
        editor(holding: path)?.editor.text ?? (try? vault.readNote(at: path))
    }
}
