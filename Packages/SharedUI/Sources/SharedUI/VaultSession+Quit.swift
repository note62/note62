import VaultKit

// Quitting with typed text that cannot be written.

extension VaultSession {
    /// Names of the notes with typed text that quitting would lose (see `OpenNote.textWouldBeLostOnQuit`). Writes what
    /// can be written first.
    /// Whether any note holds typed text that is not on disk (also when a copy writer exists: it needs the folder of
    /// the vault just like the note does).
    func hasUnsavedText() -> Bool {
        ([openNote] + unsavedClosedNotes.map(Optional.some)).compactMap { $0 }.contains { note in
            note.flushNow()
            return note.editor.isDirty
        }
    }

    public func notesAtRiskOnQuit() -> [String] {
        commitPendingForms()
        return ([openNote] + unsavedClosedNotes.map(Optional.some)).compactMap { $0 }
            .filter { $0.textWouldBeLostOnQuit() }
            .map { VaultPath.name(of: $0.path) } + journalsWithDraftText
    }

    /// The app stays open after ``notesAtRiskOnQuit()``: the copies it wrote go, the text is still in the editors.
    public func quitWasCancelled() {
        for note in ([openNote] + unsavedClosedNotes.map(Optional.some)).compactMap({ $0 }) { note.removeQuitCopy() }
    }
}
