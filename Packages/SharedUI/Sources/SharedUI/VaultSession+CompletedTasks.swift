import Foundation
import TasksKit
import VaultKit

extension VaultSession {
    /// The number of completed and cancelled tasks "Delete Completed and Cancelled Tasks…" would delete from the note
    /// (docs/07, #1097), 0 when it has none (the item is disabled); nil when the action is not offered: not a Markdown
    /// note, a locked note that is not open in an editor, a note that is being locked or cannot be read.
    public func completedTaskCount(inNote path: String) -> Int? {
        guard let text = completedTaskSource(path) else { return nil }
        return CompletedTaskCleanup.make(in: text)?.count ?? 0
    }

    /// Deletes the completed and cancelled tasks of the note (``CompletedTaskCleanup``). A note open in an editor
    /// changes there: one edit that Undo takes back, saved as usual (and so kept in the version history). Any other
    /// note is written keeping its BOM and line endings, only while the file is still what was read; its earlier text
    /// goes to the version history first. Returns the number of deleted tasks, 0 when nothing changed.
    /// - Throws: a `VaultError` when the note cannot be read or written.
    @discardableResult
    public func deleteCompletedTasks(inNote path: String) async throws -> Int {
        guard completedTaskSource(path) != nil else { return 0 }
        if let open = editor(holding: path) {
            guard let cleanup = CompletedTaskCleanup.make(in: open.editor.text) else { return 0 }
            return open.editor.applyAppTextChange(to: cleanup.text) ? cleanup.count : 0
        }
        let vault = vault
        let read = try await OffMain.job { () throws -> (String, CompletedTaskCleanup)? in
            let current = try vault.readNote(at: path)
            return CompletedTaskCleanup.make(in: current).map { (current, $0) }
        }.value
        guard let (current, cleanup) = read else { return 0 }
        let recorder = versionHistoryDirectory.map {
            SaveVersionRecorder(directory: $0, deviceName: SyncServices.deviceName())
        }
        await recorder?.record(path: path, text: current).value
        try await OffMain.job {
            try vault.replaceNoteKeepingForm(cleanup.text, at: path, ifUnchangedFrom: current)
        }.value
        recorder?.record(path: path, text: cleanup.text)
        await handle([.changed(path)])
        return cleanup.count
    }

    /// Whether the menus offer the action for the note at all, without reading it (the tree asks for every row): a
    /// Markdown note that is not being locked, and a locked one only while an editor has it open (unlocked).
    public func offersCompletedTaskCleanup(_ path: String) -> Bool {
        guard root.item(at: path)?.kind == .note, !DiagramFile.isDiagram(path), !CSVFile.isCSV(path),
            !DataFile.isDataFile(path), !isHeldByMove(path)
        else { return false }
        return !isLockedPath(path) || editor(holding: path) != nil
    }

    /// The text the cleanup works on, nil when the action is not offered for the note.
    private func completedTaskSource(_ path: String) -> String? {
        guard offersCompletedTaskCleanup(path) else { return nil }
        if let open = editor(holding: path) { return open.editor.text }
        return try? vault.readNote(at: path)
    }
}
