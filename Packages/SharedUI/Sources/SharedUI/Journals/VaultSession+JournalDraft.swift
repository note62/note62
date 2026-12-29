import Foundation
import VaultKit

// The field of New Entry in the page of a journal on the Mac (ADR 0015, docs/09). The window keeps it, not the page:
// what is typed there is no note yet, so it must outlive another tab, a rename of the journal and its lock.

extension VaultSession {
    /// Whether an entry that is empty when the window shows another note goes (the Mac; a view of the iPhone does it).
    public var removesEntriesLeftEmpty: Bool {
        get { items.removesEntriesLeftEmpty }
        set { items.removesEntriesLeftEmpty = newValue }
    }

    func noteDidChange(from old: NoteState) {
        if items.removesEntriesLeftEmpty, let left = old.path, left != note.path {
            // A journal that closes right after it was left waits: the text of a closed one is not read.
            items.entriesBeingLeft += 1
            Task { [weak self] in
                await self?.removeEmptiedJournalEntry(at: left)
                self?.items.entriesBeingLeft -= 1
                self?.closeLeftJournals()
            }
        }
        shownPlaceDidChange()
    }

    /// The entry that is being written in the page of `journal`.
    public func journalDraft(in journal: String) -> NewJournalEntryModel? {
        items.journalDrafts.first { VaultPath.normalized($0.journal) == VaultPath.normalized(journal) }
    }

    /// The entry that the page shows. While the journal is closed only one that could not be saved: it stays in front
    /// and says why.
    func shownJournalDraft(in journal: String, isClosed: Bool) -> NewJournalEntryModel? {
        guard let draft = journalDraft(in: journal) else { return nil }
        return isClosed && draft.error == nil ? nil : draft
    }

    /// Opens the empty field, or the one that is open already.
    public func beginJournalEntry(in journal: String) {
        guard journalDraft(in: journal) == nil, let draft = newJournalEntry(in: journal) else { return }
        items.journalDrafts.append(draft)
    }

    /// Cancel: what is typed goes. Only the view asks before.
    public func discardJournalDraft(_ draft: NewJournalEntryModel) async {
        guard !draft.isSaving else { return }
        items.journalDrafts.removeAll { $0 === draft }
        draft.text = ""
        await draft.discardIfEmpty()
    }

    /// Writes the entry and closes the field: Done, another tab, and the lock of the journal (the public key is
    /// enough). An empty field only closes. When it fails the field stays with its text and says why.
    public func finishJournalDraft(_ draft: NewJournalEntryModel) async {
        guard items.journalDrafts.contains(where: { $0 === draft }), !draft.isSaving else { return }
        if draft.hasText {
            guard await draft.save() != nil else { return }
        } else {
            await draft.discardIfEmpty()
        }
        items.journalDrafts.removeAll { $0 === draft }
    }

    /// Photos for the entry: it is made (encrypted in a protected journal), opens in the editor and the files go to
    /// its end the way a chosen attachment does. When nothing could be put in, an entry without a text goes again.
    public func addPhotos(_ files: [URL], to draft: NewJournalEntryModel) async {
        guard !files.isEmpty, let path = await draft.makeForPicture() else { return }
        items.journalDrafts.removeAll { $0 === draft }
        openCreated(path)
        await noteTask?.value
        guard !insertAttachments(files.map { .file($0) }, into: path, mode: .embed), !draft.hasText else { return }
        let journal = draft.journal
        if await draft.discardIfEmpty() { showJournal(atPath: journal) }
    }

    /// The fields follow their journal to its new place.
    func remapJournalDrafts(_ moves: [(from: String, to: String)]) {
        for (index, draft) in items.journalDrafts.enumerated() {
            let journal = Self.moved(draft.journal, by: moves)
            guard journal != draft.journal else { continue }
            let moved = NewJournalEntryModel(session: self, journal: journal, date: draft.date)
            moved.text = draft.text
            moved.place = draft.place
            items.journalDrafts[index] = moved
        }
    }

    /// The journals with a text in the field, for the question before quitting.
    var journalsWithDraftText: [String] {
        items.journalDrafts.filter(\.hasText).map { VaultPath.name(of: $0.journal) }
    }
}
