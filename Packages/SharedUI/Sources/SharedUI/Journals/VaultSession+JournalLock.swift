import Foundation
import LockKit
import VaultKit

// The lock of one journal (ADR 0015, docs/16): who may read, opening and closing.

extension VaultSession {
    /// The unlocked keys for showing, printing or exporting the content of `path`; `nil` while the notes are locked or
    /// `path` lies in a closed journal. Work that shows nothing (links of a rename, the use of attachments, the
    /// recovery) takes `locks.currentSession`.
    func session(for path: String) -> LockSession? {
        guard let session = locks.currentSession, !vault.isInClosedJournal(path) else { return nil }
        return session
    }

    /// Whether protected content at `path` can be shown now. A view that asks follows the lock and the journals.
    public func canRead(_ path: String) -> Bool {
        _ = locks.journalRevision
        return locks.state == .unlocked && !vault.isInClosedJournal(path)
    }

    /// Whether `path` lies in a protected journal that is closed. A view that asks follows the journals.
    public func isInClosedJournal(_ path: String) -> Bool {
        _ = locks.journalRevision
        return vault.isInClosedJournal(path)
    }

    /// A journal stayed open because its text could not be saved; the app tells the user and clears it.
    public var journalNotClosed: Bool {
        get { items.journalNotClosed }
        set { items.journalNotClosed = newValue }
    }

    /// Opens the protected journal that `path` lies in, in every window of the vault. Only after the person has proved
    /// who they are (``UnlockPanelModel``); nothing opens while the notes are locked.
    func openJournal(containing path: String) {
        let journals = vault.protectedJournals(containing: path)
        guard locks.state == .unlocked, !journals.isEmpty else { return }
        vault.journalGate.open(journals)
        for window in windowsOfVault { window.journalsDidChange(journals, opened: true) }
    }

    /// Closes the protected journal that `path` lies in, in every window. `false`: something typed in it could not be
    /// saved (or a change of locked notes is running), so it stays open everywhere.
    @discardableResult
    public func closeJournal(containing path: String) -> Bool {
        // Of the open ones, not of the marks: while the protection of a folder is removed, its mark is gone already.
        let path = JournalGate.comparable(path)
        return closeJournals(vault.journalGate.openJournals.filter { JournalGate.isWithin(path, $0) })
    }

    /// Saves what is typed in the journals in every window first; only when all of it is written the content goes.
    @discardableResult
    func closeJournals(_ journals: [String]) -> Bool {
        let journals = journals.filter { vault.journalGate.isOpen($0) }
        guard !journals.isEmpty else { return true }
        let windows = windowsOfVault
        guard windows.allSatisfy({ $0.items.lockedRefactorsRunning == 0 }) else {
            vault.journalGate.closeLater(journals)
            return false
        }
        for window in windows where !window.saveText(of: journals) {
            window.journalNotClosed = true
            return false
        }
        vault.journalGate.close(journals)
        for window in windows {
            window.dropContent(of: journals)
            window.journalsDidChange(journals, opened: false)
        }
        return true
    }

    /// Locks the notes because the window goes away: a journal that another window shows stays open there.
    @discardableResult
    public func lockNotesOfClosingWindow() -> Bool {
        items.windowIsClosing = true
        defer { items.windowIsClosing = false }
        return locks.lock()
    }

    /// The notes of this window were locked: its journals close with them. When only the window went away, a journal
    /// that another window shows stays open there.
    func closeJournalsAfterLock() {
        let others = siblingSessions()
        let open = vault.journalGate.openJournals
        for journal in open where !(items.windowIsClosing && others.contains { $0.shows(journal) }) {
            closeJournals([journal])
        }
    }

    /// Runs `work`, which writes the notes `paths` readable, and nothing locks or closes until it is done. `nil`: the
    /// notes were locked, or one of `journals` or a journal of `paths` closed before it began; nothing was done.
    func holdingOpenJournals<T: Sendable>(
        _ journals: [String], of paths: [String], _ work: () async -> T
    ) async -> T? {
        guard locks.currentSession != nil, journals.allSatisfy(vault.journalGate.isOpen),
            !vault.isAnyInClosedJournal(paths)
        else { return nil }
        holdLockedKey()
        defer { releaseLockedKey() }
        return await work()
    }

    /// The work with the key in this window is done: closes the journals that waited for it.
    func closeWaitingJournals() { closeJournals(vault.journalGate.takeWaiting()) }

    /// The marks may have changed on the disk (a synchronization, another program), so a folder whose content this
    /// window shows can be a closed journal now: what is typed is saved and the content goes. When it cannot be saved,
    /// the journal counts as open and the window says so, like when closing one. Runs with every tick of the lock.
    func followJournalMarks() {
        guard !isStopped, locks.state == .unlocked, items.lockedRefactorsRunning == 0 else { return }
        let closed = vault.closedJournals()
        let arrived = closed.subtracting(items.closedJournals).sorted()
        items.closedJournals = closed
        guard !arrived.isEmpty else { return }
        guard saveText(of: arrived) else {
            vault.journalGate.open(arrived)
            journalNotClosed = true
            return
        }
        dropContent(of: arrived)
        journalsDidChange(arrived, opened: false)
    }

    // MARK: - One window

    private var windowsOfVault: [VaultSession] { (isStopped ? [] : [self]) + siblingSessions() }

    private func isIn(_ path: String, _ journals: [String]) -> Bool {
        let path = JournalGate.comparable(path)
        return journals.contains { JournalGate.isWithin(path, JournalGate.comparable($0)) }
    }

    /// Whether this window shows content of the journal: an entry in the editor or a file of it.
    func shows(_ journal: String) -> Bool {
        guard locks.state == .unlocked else { return false }
        if let open = openNote, isIn(open.path, [journal]) { return true }
        return openAttachmentPath.map { isIn($0, [journal]) } ?? false
    }

    /// Writes what is typed in entries of the journals, also in those that were closed with a failed write.
    private func saveText(of journals: [String]) -> Bool {
        if let open = openNote, isIn(open.path, journals) {
            commitPendingForms()
            guard saveBeforeLocking(open) else { return false }
        }
        for kept in unsavedClosedNotes where isIn(kept.path, journals) {
            guard saveBeforeLocking(kept) else { return false }
        }
        return true
    }

    /// Drops the text of the journals from the editor (it is saved).
    private func dropContent(of journals: [String]) {
        guard let path = note.path, isLockedPath(path), isIn(path, journals) else { return }
        switch note {
        case .loading, .loaded:
            noteTask?.cancel()
            closeOpenNote()
            note = .locked(path: path)
        default: break
        }
    }

    /// What was made from protected content goes (the page of the preview, a plan of a rename), and what can be read
    /// now is read again. Only `journals` are noted: a mark that arrived for another one waits for the next tick,
    /// which closes its notes.
    private func journalsDidChange(_ journals: [String], opened: Bool) {
        let journals = Set(journals.map(JournalGate.comparable))
        if opened {
            items.closedJournals.subtract(journals)
        } else {
            items.closedJournals.formUnion(journals.intersection(vault.closedJournals()))
        }
        locks.journalRevision += 1
        attachmentGeneration += 1
        if opened {
            locks.notifyUnlocked()
            if case .locked(let path) = note, session(for: path) != nil { loadNote(path) }
        } else {
            locks.notifyLocked()
        }
    }
}
