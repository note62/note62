import Foundation

// The last window closes and the vault stays open in the background (docs/09, "The vault after the last window").

extension VaultSession {
    /// Writes everything typed and closes the editors: the window goes away, or the vault with it.
    func putWindowAway() {
        homeStartTask?.cancel()
        recordCaret()
        persistWorkspace()
        // Before the note is closed and the notes are locked: what protects a drawing is judged as it was drawn.
        for keep in openDrawings.values { keep() }
        closeEntryDrafts()
        openNote?.close(finally: true)
        for kept in unsavedClosedNotes { kept.close(finally: true) }
        unsavedClosedNotes = []
    }

    /// The window goes away and the session goes on without one, as after an opening with ``VaultStart/withoutWindow``:
    /// what is typed is written, the notes and journals lock as when the vault closes, and the tabs go (they are
    /// stored). The index, the watcher and the synchronization do not notice. ``fillWindow(_:)`` shows it in a window again.
    func leaveWindow() {
        guard !isStopped else { return }
        commitPendingForms()
        putWindowAway()
        // From here on the stored tabs are left alone, also by a start that is still running.
        workspaceReady = false
        startMode = .withoutWindow
        // It is closed: what could not be written was asked about before the window closed, and must not stop the lock.
        openNote = nil
        lockNotesOfClosingWindow()
        // While a rename holds the key, the notes lock right after it; nobody has to be told.
        locks.dismissLockBlocked()
        finishDraftsOfClosedPages()
        tabs = []
        activeTabID = nil
        showEmpty()
        pruneDrafts()
        selection = nil
        items.treeSelection = TreeSelection()
        expanded = []
        rebuildRows()
        dismissLastRefactor()
        dismissLastTrashed()
        requestedListSection = nil
        // They hold the views of the window, with the page of the preview.
        attachmentOpener = nil
        tagOpener = nil
        attachmentPicker = nil
        drawingOverwritten = nil
    }

    /// The fields of New Entry are written when their page goes away. One that cannot be written was asked about.
    private func finishDraftsOfClosedPages() {
        let drafts = items.journalDrafts
        guard !drafts.isEmpty else { return }
        Task {
            for draft in drafts { await finishJournalDraft(draft) }
            items.journalDrafts.removeAll { draft in drafts.contains { $0 === draft } }
        }
    }
}
