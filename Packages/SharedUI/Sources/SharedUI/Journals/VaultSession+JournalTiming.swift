import Foundation
import VaultKit

// A protected journal closes `lockAfter` seconds after it was left: after no window of the vault shows it or one of
// its entries (ADR 0015, docs/16).

extension VaultSession {
    /// The window shows something else now: remembers since when an open journal is not shown anywhere. One without a
    /// delay closes right after this change is done.
    func shownPlaceDidChange() {
        guard noteWhichJournalsAreShown() else { return }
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
        for journal in gate.openJournals {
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

    /// `true`: a journal was left just now.
    @discardableResult
    private func noteWhichJournalsAreShown() -> Bool {
        let gate = vault.journalGate
        let journals = gate.openJournals
        guard !journals.isEmpty else { return false }
        let (windows, now) = (windowsOfVault, locks.services.now())
        var isLeft = false
        for journal in journals {
            let shown = windows.contains { $0.shows(journal) }
            if gate.setShown(shown, journal, at: now) { isLeft = true }
        }
        return isLeft
    }
}
