import EditorKit
import Foundation
import IndexKit
import TasksKit
import VaultKit

// What a click on a notification and its buttons do to the note.

extension TaskNotificationService {
    private static var taskGoneText: String { String(localized: "The task is no longer where the notification says.") }

    /// A task of a locked note, or of one that is being locked, is not changed from a notification; the user is told.
    private func refusesLockedNote(_ path: String, in session: VaultSession) -> Bool {
        if LockedNoteName.isLocked(VaultPath.name(of: path)) {
            fail(
                String(localized: "The task is in a locked note, so the notification cannot change it."),
                in: session.vault.id)
            return true
        }
        return refusesWhileLocking(path, in: session)
    }

    /// A note that is being encrypted is replaced by its locked file, so a change written now would be lost.
    private func refusesWhileLocking(_ path: String, in session: VaultSession) -> Bool {
        guard session.isHeldByMove(path) else { return false }
        fail(String(localized: "The note is being locked, so nothing was written."), in: session.vault.id)
        return true
    }

    /// What the user is told when the write failed: the note began to be locked after the action had checked it (the
    /// vault refused the write), or the system's own text.
    private static func failureText(_ error: any Error) -> String {
        if case VaultError.noteBeingLocked = error {
            return String(localized: "The note is being locked, so nothing was written.")
        }
        return (error as NSError).localizedDescription
    }

    /// Saves what was typed in the open note and returns `line` of the file as the file has it after the save: the save
    /// may give the note what the editor adds (the stable ID, docs/02), and the line of the index is counted without it.
    private static func save(_ open: OpenNote, movingLine line: Int) -> Int {
        guard open.conflict == nil, open.isDirty else { return line }
        open.editor.repairForSave()
        let written = open.editor.editorLine(DiskLine(line))
        open.flushNow()
        return open.isDirty ? line : written.value
    }

    /// Does what the response asks for. Returns when the note is written (or when nothing was changed).
    /// - Returns: whether a button wrote to the note.
    @discardableResult
    public func perform(_ response: TaskNotificationResponse, in session: VaultSession) async -> Bool {
        // The task may have moved or the note been renamed since the notification was planned: the index knows.
        // Only the place comes from the index: the line that was shown in the notification stays the one the action
        // looks for, so a task that was edited since (a new due date, done in the editor) is not changed by a
        // notification that no longer describes it.
        var path = response.notePath
        var line = response.line
        let source = response.source
        if let found = try? await session.index?.task(id: response.taskID) {
            path = found.notePath
            line = found.line
            // The task of this identity is finished or was edited: the notification describes something that is
            // gone, so a task with the same text elsewhere must not be taken for it.
            let alive = found.task.state == .open || found.task.state == .inProgress
            if case .action = response.kind, !alive || found.task.source != source {
                fail(Self.taskGoneText, in: session.vault.id)
                return false
            }
        }
        switch response.kind {
        case .open:
            session.open(path, line: .disk(DiskLine(line)))
            if let shown = session.openNotePath, VaultPath.normalized(shown) == VaultPath.normalized(path) {
                noteOpened?(session)
            }
        case .action(let action):
            if refusesLockedNote(path, in: session) { return false }
            if let open = session.openNote, VaultPath.normalized(open.path) == VaultPath.normalized(path) {
                // What was typed in the editor goes to the file first; the editor takes the change back. When it
                // cannot be written (a conflict nobody settled, a failed write) the file is not touched.
                line = Self.save(open, movingLine: line)
                guard open.conflict == nil, !open.isDirty else {
                    fail(
                        String(localized: "The note has unsaved changes that could not be written."),
                        in: session.vault.id)
                    return false
                }
            }
            let context = ReminderActionContext(
                now: now(), timeZone: timeZone(), snooze: TimeInterval(preferences.snoozeMinutes * 60),
                occurrence: response.occurrence)
            let vault = session.vault
            let (path, line) = (path, line)
            let outcome = await Task.detached(priority: .userInitiated) { () -> Result<Bool, any Error> in
                Result {
                    // Only the line of the task changes: the note is read as bytes (the BOM stays), changed as text
                    // and replaced only while it is still what was read. A note that changed meanwhile is read and
                    // changed again, so a change of somebody else is never overwritten.
                    for _ in 0..<4 {
                        let (text, hasBOM) = try vault.readNoteKeepingBOM(at: path)
                        guard
                            let changed = action.apply(
                                to: text, line: line, expectedSource: source, context: context)
                        else { return false }
                        do {
                            try vault.replaceNote((hasBOM ? "\u{FEFF}" : "") + changed, at: path, ifUnchangedFrom: text)
                            return true
                        } catch VaultError.conflict {
                            continue
                        }
                    }
                    throw ActionConflict()
                }
            }.value
            switch outcome {
            case .success(true):
                await session.handle([.changed(path)])
                return true
            case .success(false): fail(Self.taskGoneText, in: vault.id)
            case .failure(is ActionConflict):
                fail(
                    String(
                        localized:
                            "The note was changed by someone else while the task was being changed. Nothing was overwritten."
                    ), in: vault.id)
            case .failure(let error): fail(Self.failureText(error), in: vault.id)
            }
        }
        return false
    }
}

/// The note kept changing under the action, so nothing was written.
private struct ActionConflict: Error {}
