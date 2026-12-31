import Foundation
import VaultKit

// A protected journal closes `lockAfter` seconds after it was left: after no window of the vault shows it or one of
// its entries (ADR 0015, docs/16).

extension VaultSession {
    /// The window shows something else now: remembers since when an open journal is not shown anywhere. One without a
    /// delay closes right after this change is done, and coming back counts only then too: on the way from an image to
    /// another note the entry under the image is not shown.
    func shownPlaceDidChange() {
        guard noteWhichJournalsAreShown(whileChanging: true) else { return }
        Task { [weak self] in self?.closeLeftJournals() }
    }

    /// The attachment in the middle column changed.
    func attachmentPlaceDidChange() {
        if openAttachmentPath != nil { taskView = nil }
        shownPlaceDidChange()
    }

    /// Every few seconds: the marks on the disk first, then the time.
    func lockDidTick() {
        followJournalMarks()
        closeLeftJournals()
    }

    /// Closes the journals whose time ran out. Runs with every tick of the lock, so one whose text could not be saved
    /// is tried again.
    func closeLeftJournals() {
        let gate = vault.journalGate
        guard !isStopped, !gate.openJournals.isEmpty else { return }
        noteWhichJournalsAreShown()
        let settings = JournalStore(vault: vault).marks().journals
        let leaving = windowsOfVault.flatMap(\.items.entriesBeingLeft.values).map(\.path)
        for journal in gate.openJournals where !leaving.contains(where: { isIn($0, [journal]) }) {
            guard let left = gate.leftSince(journal) else { continue }
            // A damaged mark has no settings: the standard time.
            let own = settings.first { JournalGate.comparable($0.path) == journal }
            let delay = TimeInterval((own ?? JournalSettings(path: journal)).lockAfter)
            let away = locks.services.now().timeIntervalSince(left)
            // A clock that was moved back must not keep the journal open.
            if away >= delay || away < 0 { closeJournals([journal], byItself: true) }
        }
    }

    /// Keeps the journal that `path` is or lies in open while a view of this window shows it: a file over the window,
    /// or the page of the journal itself (then `path` is the journal). Until ``endShowingFile(_:)``.
    public func beginShowingFile(_ path: String) -> UUID {
        let id = UUID()
        items.shownFiles[id] = path
        shownPlaceDidChange()
        return id
    }

    public func endShowingFile(_ id: UUID) {
        guard items.shownFiles.removeValue(forKey: id) != nil else { return }
        shownPlaceDidChange()
    }

    /// `whileChanging`: one that is shown again is not noted yet. `true`: a journal was left or is shown again.
    @discardableResult
    private func noteWhichJournalsAreShown(whileChanging: Bool = false) -> Bool {
        let gate = vault.journalGate
        let journals = gate.openJournals
        guard !journals.isEmpty else { return false }
        let (windows, now) = (windowsOfVault, locks.services.now())
        var isChanged = false
        for journal in journals {
            let shown = windows.contains { $0.shows(journal) }
            if shown, whileChanging {
                if gate.leftSince(journal) != nil { isChanged = true }
            } else if gate.setShown(shown, journal, at: now) {
                isChanged = true
            }
        }
        return isChanged
    }
}
