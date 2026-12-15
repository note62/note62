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
        // The rewrite records that exist before the read: the text read has what they did (a plain note gets its links
        // rewritten at once), a record that comes later does not (docs/16).
        let included = rewriteInclusion()
        noteTask = Task { [weak self] in
            // When the read began: a read that began before an own write finished can show the older file.
            let started = Date()
            let result = await OffMain.job { () -> Result<String, NoteFailure> in
                do { return .success(try vault.readNote(at: path)) } catch { return .failure(NoteFailure(error)) }
            }.value
            guard let self, !Task.isCancelled, self.note.path == path else { return }
            switch result {
            case .success(let text):
                self.present(text, at: path, access: nil, readStartedAt: started, includedRewrites: included)
            case .failure(let failure):
                self.note = .failed(path: path, failure)
                self.pendingReveal = nil
                self.noteBecameUnreadable(path)
            }
        }
    }

    /// Shows the text of a note that was read (or decrypted); `readStartedAt` is when the read began (no default).
    /// `includedRewrites` are the rewrite records that existed before the text was read (a plain note).
    func present(
        _ text: String, at path: String, access: OpenNote.Access?, readStartedAt: Date,
        includedRewrites: RewriteInclusion? = nil
    ) {
        note = .loaded(path: path, text: text)
        if let current = openNote, current.path == path {
            if current.diskDidChange(text, readStartedAt: readStartedAt), let access { current.use(access) }
            // The editor has the text read now only when it has no changes of its own.
            if !current.isDirty { current.includedRewrites = includedRewrites }
        } else {
            closeOpenNote()
            weak var created: OpenNote?
            let opened = OpenNote(
                vault: vault, path: path, text: text, autosaveDelay: autosaveDelay, access: access,
                lockedCopy: { [weak self] in self?.lockedCopyWriter(included: created?.includedRewrites) })
            created = opened
            opened.includedRewrites = includedRewrites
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

    /// An encrypted copy of a plain note that was locked elsewhere meanwhile, never replacing a file. It is stamped
    /// with the records `included` (those that existed when the editor last took the text from the disk, docs/16): the
    /// records that came later are not in the text, so they are replayed on the copy. `nil` when the vault has no key.
    func lockedCopyWriter(included: RewriteInclusion?) -> OpenNote.CopyWriter? {
        guard let key = try? locks.publicKey() else { return nil }
        let vault = vault
        return { text, copyPath in
            let encrypted = try LockedFile.encrypt(Data(text.utf8), to: key)
            try included?.stamp(encrypted, at: copyPath)  // the copy is not written without them
            try vault.createFile(encrypted, at: copyPath)
        }
    }
}
