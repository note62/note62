import Foundation
import LockKit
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
            }
        }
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
                lockedCopy: { [weak self] in self?.lockedCopyWriter() })
            openNote = opened
            // Attachments of a locked note would have to be encrypted too (docs/16): not yet.
            // A diagram source is plain text: no attachments, links, tags or templates (docs/03).
            if !DiagramFile.isDiagram(path) {
                if !isLockedPath(path) { connectAttachments(of: opened) }
                connectLinks(of: opened)
            }
        }
        applyPendingReveal(path)
    }

    /// An encrypted copy of a plain note that was locked elsewhere meanwhile, never replacing a file; stamped as a new
    /// note (its text has every rewrite record, docs/16). `nil` when the vault has no key.
    func lockedCopyWriter() -> OpenNote.CopyWriter? {
        guard let key = try? locks.publicKey() else { return nil }
        let vault = vault
        let included = rewriteInclusion()
        return { text, copyPath in
            let encrypted = try LockedFile.encrypt(Data(text.utf8), to: key)
            try included?.stamp(encrypted, at: copyPath)  // the copy is not written without them
            try vault.createFile(encrypted, at: copyPath)
        }
    }
}
