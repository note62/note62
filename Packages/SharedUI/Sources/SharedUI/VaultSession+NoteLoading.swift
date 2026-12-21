import Foundation
import VaultKit

extension VaultSession {
    /// Lets the open note ask the index who else holds its stable ID (``OpenNote/resolveStableID(holders:)``), once the
    /// index is ready: one still being built could lack the note that holds the same ID, and the note asks about an
    /// ID only once.
    func connectStableID(of note: OpenNote) {
        guard let index, indexState == .ready else { return }
        note.resolveStableID { try await index.notes(stableID: $0).map(\.path) }
    }

    /// A note that is not readable any more keeps its editor while it has unsaved changes (they must not be
    /// lost), otherwise the editor goes away.
    func noteBecameUnreadable(_ path: String) {
        if let current = openNote, current.path == path, current.isDirty { return }
        closeOpenNote()
    }

    /// Reads the note off the main thread. A read that finishes after another note was opened is dropped.
    func loadNote(_ path: String) {
        noteTask?.cancel()
        if isLockedPath(path) {
            loadLockedNote(path)
            return
        }
        let vault = vault
        noteTask = Task { [weak self] in
            // When the read began: a read that began before an own write finished can show the older file.
            let started = Date()
            let result = await OffMain.job { () -> Result<String, NoteFailure> in
                do { return .success(try vault.readNote(at: path)) } catch { return .failure(NoteFailure(error)) }
            }.value
            guard let self, !Task.isCancelled, self.note.path == path else { return }
            switch result {
            case .success(let text): self.present(text, at: path, access: nil, readStartedAt: started)
            case .failure(let failure):
                self.note = .failed(path: path, failure)
                self.pendingReveal = nil
                self.noteBecameUnreadable(path)
                if failure == .notFound { self.closeTabsOfVanishedNote(path) }
            }
        }
    }

    /// Keeps the versions of what the editor saves, with or without synchronization (docs/06). Not for a locked note
    /// (the editor also refuses it for any note that has an encrypting access).
    private func saveVersionRecorder(for path: String) -> SaveVersionRecorder? {
        guard let directory = versionHistoryDirectory, !isLockedPath(path) else { return nil }
        return SaveVersionRecorder(directory: directory, deviceName: SyncServices.deviceName())
    }

    /// The versions the editor keeps are plain text: they go when a note is locked (docs/16), also without synchronization.
    func keepVersionsWhenSaving() {
        guard let directory = versionHistoryDirectory else { return }
        let recorder = SaveVersionRecorder(directory: directory, deviceName: SyncServices.deviceName())
        _ = addProtectionStep { paths in try await recorder.forgetVersions(of: paths) }
        Task { await recorder.forgetVersionsOfLockedNotes(in: vault.rootURL) }
    }

    /// After a locking: the editor of an attachment that was encrypted with its note is settled after the protection
    /// step, so its last save is swept here (the plain file is gone and the locked one is there).
    func forgetSavedVersionsOfLockedNotes() async {
        guard let directory = versionHistoryDirectory else { return }
        await SaveVersionRecorder(directory: directory, deviceName: SyncServices.deviceName())
            .forgetVersionsOfLockedNotes(in: vault.rootURL)
    }

    /// Shows the text of a note that was read (or decrypted); `readStartedAt` is when the read began (no default).
    func present(_ text: String, at path: String, access: OpenNote.Access?, readStartedAt: Date) {
        note = .loaded(path: path, text: text)
        if let current = openNote, current.path == path {
            if current.diskDidChange(text, readStartedAt: readStartedAt), let access { current.use(access) }
        } else {
            closeOpenNote()
            let opened = OpenNote(
                vault: vault, path: path, text: text, autosaveDelay: autosaveDelay, access: access,
                lockedCopy: { [weak self] in self?.lockedCopyWriter() }, versions: saveVersionRecorder(for: path),
                assignsStableID: true)
            openNote = opened
            connectStableID(of: opened)
            // Attachments of a locked note would have to be encrypted too (docs/16): not yet.
            // A diagram source is plain text: no attachments, links, tags or templates (docs/03).
            if !DiagramFile.isDiagram(path), !CSVFile.isCSV(path), !DataFile.isDataFile(path) {
                if !isLockedPath(path) { connectAttachments(of: opened) }
                connectLinks(of: opened)
            }
        }
        applyPendingReveal(path)
    }
}
