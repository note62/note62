import Foundation
import VaultKit

// An entry that was left empty is removed (ADR 0015): what counts as leaving it, and that its journal closes after it
// and not before, because nothing in a closed journal is read. For platforms with
// ``PlatformAbilities/removesEmptiedEntries``.

extension VaultSession {
    /// The editor shows something else now. Its text is saved already.
    func noteDidChange(from old: NoteState) {
        if case .loaded(let path, _) = old, path != note.path { entryWasLeft(path) }
        shownPlaceDidChange()
    }

    /// The person left the note of the editor without opening another one: a list or the page of a journal is on
    /// screen. An entry without text closes then; any other note stays in the editor.
    public func openNoteWasLeft() {
        if let path = openNote?.path { entryWasLeft(path) }
    }

    /// The person locks the journal that `path` is or lies in. `false`: it stays open (``closeJournal(containing:)``).
    @discardableResult
    public func leaveAndCloseJournal(containing path: String) async -> Bool {
        let journals = vault.protectedJournals(containing: path)
        if let open = openNote?.path, isIn(open, journals) {
            await removeLeftEntry(open)
        }
        return closeJournal(containing: path)
    }

    private func entryWasLeft(_ path: String) {
        guard isPossibleEntry(path) else { return }
        // Its journal counts as left now, but closes only after the entry is dealt with.
        let id = UUID()
        items.entriesBeingLeft[id] = path
        Task {
            await removeLeftEntry(path)
            items.entriesBeingLeft[id] = nil
            closeLeftJournals()
        }
    }

    /// Says without reading anything whether the note can be an entry; a rename moves its file itself.
    private func isPossibleEntry(_ path: String) -> Bool {
        abilities.removesEmptiedEntries && !isStopped && !pathsInRefactor.contains(path)
            && JournalEntryName(fileName: VaultPath.name(of: path)) != nil
    }

    /// Removes the entry when it has no text; the editor closes first when it still has it.
    private func removeLeftEntry(_ path: String) async {
        guard isPossibleEntry(path) else { return }
        let opened = noteOpenCount
        let vault = vault
        guard await OffMain.job({ Self.isJournalEntry(path, in: vault) }).value else { return }
        if let open = openNote, open.path == path {
            // Opened again meanwhile, or another window works with it.
            guard noteOpenCount == opened, !siblingSessions().contains(where: { $0.note.path == path }) else { return }
            commitPendingForms()
            guard JournalReader.isEmpty(open.editor.text), saveBeforeLocking(open) else { return }
            closeOpenNote()
            note = .none
        }
        await removeEmptiedJournalEntry(at: path)
    }
}
