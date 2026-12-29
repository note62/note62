import Foundation
import LockKit
import VaultKit

// The lock of one journal (ADR 0015, docs/16): who may read, opening and closing. When it closes by itself is in
// VaultSession+JournalTiming.swift.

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

    /// Whether the note of the editor is on screen. The iPhone keeps the note when the person goes back to a list, the
    /// iPad under the page of a journal and the detail of a habit.
    public var noteIsOnScreen: Bool {
        get { items.noteIsOnScreen }
        set {
            let wasOnScreen = items.noteIsOnScreen
            items.noteIsOnScreen = newValue
            if wasOnScreen, !newValue { openNoteWasLeft() }
            shownPlaceDidChange()
        }
    }

    /// Opens the protected journal that `path` lies in, in every window of the vault. Only after the person has proved
    /// who they are (``UnlockPanelModel``); nothing opens while the notes are locked.
    func openJournal(containing path: String) {
        let journals = vault.protectedJournals(containing: path)
        guard locks.state == .unlocked, !journals.isEmpty else { return }
        vault.journalGate.open(journals)
        for window in windowsOfVault { window.journalsDidChange(journals, opened: true) }
        shownPlaceDidChange()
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
    /// `byItself`: their time ran out; a failed save is said once, not at every attempt.
    @discardableResult
    func closeJournals(_ journals: [String], byItself: Bool = false) -> Bool {
        let journals = journals.filter { vault.journalGate.isOpen($0) }
        guard !journals.isEmpty else { return true }
        let windows = windowsOfVault
        guard windows.allSatisfy({ $0.items.lockedRefactorsRunning == 0 }) else {
            // One whose time ran out is tried again by the next tick, if nobody came back to it.
            if !byItself { vault.journalGate.closeLater(journals) }
            return false
        }
        for window in windows where !window.saveText(of: journals) {
            if vault.journalGate.report(journals) || !byItself { window.journalNotClosed = true }
            return false
        }
        vault.journalGate.close(journals)
        for window in windows {
            window.dropContent(of: journals)
            window.journalsDidChange(journals, opened: false)
        }
        return true
    }

    /// Locks the notes because the window goes away: a journal that another window shows stays open there. A rename, a
    /// move or an undo that holds the key right now finishes first: the notes lock as soon as it releases the key
    /// (``lockWaitingForKey()``), since nobody is there to lock them again.
    @discardableResult
    public func lockNotesOfClosingWindow() -> Bool {
        items.windowIsClosing = true
        defer { items.windowIsClosing = false }
        let keyIsHeld = items.lockedRefactorsRunning > 0
        let locked = locks.lock()
        items.lockWaitsForKey = !locked && keyIsHeld
        return locked
    }

    /// The key was released: locks the notes of a window that went away or to the background meanwhile.
    func lockWaitingForKey() {
        guard items.lockWaitsForKey, items.lockedRefactorsRunning == 0 else { return }
        items.lockWaitsForKey = false
        lockNotesOfClosingWindow()
    }

    func notesDidUnlock() {
        // Unlocked again while unlocked (a reset of the password): what is shown is not dropped yet.
        if items.closedJournals == nil { items.closedJournals = vault.closedJournals() }
        if case .locked(let path) = note { loadNote(path) }
        sealKeptEntries()
        // A transition that could not be finished without the key (docs/16, journal).
        if !lockJournal.pending().isEmpty { Task { await recoverLockTransitions() } }
    }

    /// The notes of this window were locked: its journals close with them. When only the window went away, a journal
    /// that another window shows stays open there.
    func closeJournalsAfterLock() {
        (items.closedJournals, items.shownAttachments) = (nil, [])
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
        // What the window shows decides too, whatever it remembers of the marks.
        let shown = shownProtectedPaths()
        let arrived = closed.filter { journal in
            items.closedJournals?.contains(journal) != true
                || shown.contains { JournalGate.isWithin($0, journal) }
        }.sorted()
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

    /// The protected content in this window, by compared paths: the open note and the attachments that were read.
    private func shownProtectedPaths() -> Set<String> {
        var paths = items.shownAttachments
        switch note {
        case .loading(let path), .loaded(let path, _):
            if isLockedPath(path) { paths.insert(JournalGate.comparable(path)) }
        default: break
        }
        return paths
    }

    // MARK: - One window

    var windowsOfVault: [VaultSession] { (isStopped ? [] : [self]) + siblingSessions() }

    func isIn(_ path: String, _ journals: [String]) -> Bool {
        let path = JournalGate.comparable(path)
        return journals.contains { JournalGate.isWithin(path, JournalGate.comparable($0)) }
    }

    /// Whether this window shows content of the journal: an entry in the editor (also one that is just being read)
    /// or a file of it. An attachment takes the place of the note, which stays loaded under it.
    func shows(_ journal: String) -> Bool {
        guard locks.state == .unlocked else { return false }
        switch note {
        case .loading(let path), .loaded(let path, _):
            if items.noteIsOnScreen && openAttachmentPath == nil && isIn(path, [journal]) { return true }
        default: break
        }
        return (items.shownFiles.values + [openAttachmentPath].compactMap { $0 }).contains { isIn($0, [journal]) }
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
        unsavedClosedNotes.removeAll { !$0.isDirty }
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
            items.closedJournals?.subtract(journals)
        } else {
            items.closedJournals?.formUnion(journals.intersection(vault.closedJournals()))
            items.shownAttachments = items.shownAttachments.filter { path in
                !journals.contains { JournalGate.isWithin(path, $0) }
            }
        }
        locks.journalRevision += 1
        attachmentGeneration += 1
        if opened {
            locks.notifyUnlocked()
            if case .locked(let path) = note, session(for: path) != nil {
                // From now on the window shows the journal, so it does not count as left while the entry is read.
                note = .loading(path: path)
                loadNote(path)
            }
        } else {
            locks.notifyLocked()
        }
    }
}
