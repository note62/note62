import Foundation
import VaultKit

extension VaultSession {
    /// A note that is not readable any more keeps its editor while it has unsaved changes (they must not be
    /// lost), otherwise the editor goes away.
    func noteBecameUnreadable(_ path: String) {
        if let current = openNote, current.path == path, current.isDirty { return }
        closeOpenNote()
    }

    /// Reads the note off the main thread. A read that finishes after another note was opened is dropped.
    func loadNote(_ path: String) {
        noteTask?.cancel()
        // Also for a locked note, whose file would be read past the vault.
        if !vault.isDownloaded(path) {
            note = .failed(path: path, .notDownloaded)
            noteBecameUnreadable(path)
            openWhenDownloaded(path)
            return
        }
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
                if failure == .notDownloaded { self.openWhenDownloaded(path) }
            }
        }
    }

    /// Asks for the download of a note that could not be opened and opens it when it is here, unless another note
    /// was opened meanwhile.
    func openWhenDownloaded(_ path: String) {
        let vault = vault
        vault.requestDownload(path)
        noteTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard let self, !Task.isCancelled, self.note.path == path else { return }
                if vault.isDownloaded(path) { return self.loadNote(path) }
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
            opened.didStore = { [weak sync] in sync?.noteWasWritten() }
            opened.onUserEdit = { [weak self, weak opened] in
                if let opened { self?.noteWasEdited(opened.path) }
            }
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
