import Foundation
import VaultKit

// The field of New Entry in the page of a journal on the Mac (ADR 0015, docs/09). The window keeps it, not the page:
// what is in it is no note yet, so it must outlive another tab, a rename of the journal and its lock. Unlike the sheets of
// the iPhone it is not kept on the device: it is written when the page goes away, and quitting asks.

extension VaultSession {
    /// The entry that is being written in the page of `journal`.
    public func journalDraft(in journal: String) -> JournalEntryDraft? {
        items.journalDrafts.first { VaultPath.normalized($0.journal) == VaultPath.normalized(journal) }
    }

    /// The entry that the page shows. While the journal is closed only one that could not be saved: it stays in front
    /// and says why.
    func shownJournalDraft(in journal: String, isClosed: Bool) -> JournalEntryDraft? {
        guard let draft = journalDraft(in: journal) else { return nil }
        return isClosed && !draft.couldNotBeSaved ? nil : draft
    }

    /// Opens the empty field, or the one that is open already.
    public func beginJournalEntry(in journal: String) {
        guard journalDraft(in: journal) == nil, let entry = newJournalEntry(in: journal) else { return }
        items.journalDrafts.append(JournalEntryDraft(session: self, entry: entry))
    }

    /// Cancel: the text and the photos go. Only the view asks before.
    public func discardJournalDraft(_ draft: JournalEntryDraft) async {
        guard !draft.isWorking else { return }
        items.journalDrafts.removeAll { $0 === draft }
        await draft.discard()
    }

    /// Writes the entry and closes the field: Done, another tab, and the lock of the journal (the public key is
    /// enough). An empty field only closes. When it fails the field stays with its text and photos and says why.
    public func finishJournalDraft(_ draft: JournalEntryDraft) async {
        await draft.photosAreRead()
        // Somebody else may have finished it meanwhile.
        guard isOpen(draft), await draft.journalClosed() else { return }
        items.journalDrafts.removeAll { $0 === draft }
    }

    /// Photos for the entry: they wait in the field and nothing is written before ``finishJournalDraft(_:)``.
    public func addPhotos(_ files: [URL], to draft: JournalEntryDraft) async {
        // The files are chosen in a window of their own, and the entry may have been written meanwhile.
        guard isOpen(draft), !draft.isWorking else {
            if !files.isEmpty { reportClosedNote() }
            return
        }
        await draft.add(photos: files)
    }

    private func isOpen(_ draft: JournalEntryDraft) -> Bool { items.journalDrafts.contains { $0 === draft } }

    /// The fields follow their journal to its new place.
    func remapJournalDrafts(_ moves: [(from: String, to: String)]) {
        followEntryDrafts(moves)
        for draft in items.journalDrafts {
            let journal = Self.moved(draft.journal, by: moves)
            if journal != draft.journal { draft.follow(to: journal) }
        }
    }

    /// The journals with a text or a photo in the field, for the question before quitting.
    var journalsWithDraft: [String] {
        items.journalDrafts.filter(\.isUnwritten).map { VaultPath.name(of: $0.journal) }
    }
}
