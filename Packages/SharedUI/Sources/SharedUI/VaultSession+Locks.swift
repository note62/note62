import CryptoKit
import EditorKit
import Foundation
import LockKit
import VaultKit

// Locked notes of a `VaultSession` (docs/16): locking and unlocking notes and folders, opening a locked note, the
// automatic locking.
//
// The text of an unlocked note exists only in memory: the editor saves through ``OpenNote/Writer``, which
// encrypts first and replaces the `.n62lock` file atomically. No temporary plain file, no cache.

/// Why a note or a folder could not be locked or unlocked.
public enum NoteLockFailure: Error, Equatable, Sendable {
    /// The vault has no lock keys yet (set them up first).
    case notConfigured
    /// Unlocking for good needs the key in memory.
    case notUnlocked
    /// `path` is not a note of the right kind (not found, a folder, already locked / not locked).
    case notAvailable(String)
    /// The target file exists already.
    case destinationExists(String)
    /// The source changed while it was processed (a synchronization, another app): both files stay, nothing is
    /// deleted. The path is the file that holds the earlier content.
    case sourceChanged(String)
    /// The open note has an unresolved conflict with the file on disk.
    case conflict(String)
    case unreadable(String)
    /// The vault uses the hybrid post-quantum protection and this device or system cannot do it. Nothing was changed.
    case hybridUnsupported
    /// The person chose not to protect the notes when asked what to do with the conversations that cannot be encrypted
    /// (`VaultSession.confirmHistoryLoss`). Nothing was changed.
    case cancelled
    /// Part of the vault cannot be read, so it is not certain which notes use the attachments of these notes. Nothing
    /// was changed: the notes stay as they are until the whole vault can be read.
    case vaultNotFullyRead
    case failed(String)
}

/// The new path of a note that was locked or unlocked, or why it was not.
typealias NoteLockOutcome = Result<String, NoteLockFailure>

/// The result of locking or unlocking a folder: it goes on after a failure.
public struct FolderLockResult: Equatable, Sendable {
    public struct Failure: Equatable, Sendable {
        public let path: String
        public let reason: NoteLockFailure
    }

    /// The new paths of the notes that were processed.
    public var succeeded: [String] = []
    public var failures: [Failure] = []
    /// What happened to the attachments of the notes (docs/16).
    public var attachments = AttachmentProtectionReport()

    public init(succeeded: [String] = [], failures: [Failure] = []) {
        self.succeeded = succeeded
        self.failures = failures
    }
}

extension VaultSession {
    /// True for `Note.md.n62lock` and for an encrypted file the editor takes (`data.json.n62lock`).
    func isLockedPath(_ path: String) -> Bool { LockedNoteName.holdsLockedText(VaultPath.name(of: path)) }

    // MARK: - Opening

    /// Decrypts and shows a locked note when the vault is unlocked (and its journal open), otherwise the locked
    /// state.
    func loadLockedNote(_ path: String) {
        guard let unlocked = session(for: path) else {
            noteTask?.cancel()
            closeOpenNote()
            note = .locked(path: path)
            pendingReveal = nil
            return
        }
        let vault = vault
        let key = unlocked.encryptionKey
        let sessions = locks.sessionHolder
        noteTask = Task { [weak self] in
            // When the read began: a read that began before an own write finished can show the older file.
            let started = Date()
            let result = await OffMain.job { () -> Result<(String, OpenNote.Access), NoteFailure> in
                do {
                    let data = try Data(contentsOf: try vault.url(for: path))
                    let plain = try unlocked.decrypt(data)
                    guard let text = NoteText.decode(plain) else { return .failure(.notUTF8) }
                    let access = Self.lockedAccess(
                        vault: vault, path: path, key: key, sessions: sessions,
                        state: LockedFileState(data, plain: plain))
                    return .success((text, access))
                } catch let error as LockError {
                    return .failure(.other(String(describing: error)))
                } catch { return .failure(NoteFailure(error)) }
            }.value
            guard let self, !Task.isCancelled, self.note.path == path else { return }
            // Locked again while the note was read: its text is not shown.
            guard self.session(for: path) != nil else {
                self.note = .locked(path: path)
                return
            }
            switch result {
            case .success(let (text, access)):
                self.present(text, at: path, access: access, readStartedAt: started)
            case .failure(let failure):
                self.note = .failed(path: path, failure)
                self.pendingReveal = nil
                self.noteBecameUnreadable(path)
            }
        }
    }

    /// Saves a locked note: encrypt to the public key of the vault, replace the file atomically. Needs no
    /// unlocked key, so the last save after the key was dropped still works.
    ///
    /// The save is checked like the one of a plain note: the file must still be the one that was read or written last
    /// (its bytes are remembered as a SHA-256, the text cannot be compared without the key). The file is read just
    /// before the atomic replacement; unlike a plain note there is no exchange, so the window between the two is the
    /// time of one write (docs/16).
    nonisolated static func lockedAccess(
        vault: Vault, path: String, key: LockPublicKey, sessions: LockSessionHolder, state: LockedFileState
    ) -> OpenNote.Access {
        // The path of the readable file: it tells how the text is written (a data file keeps its end).
        let shown = DiagramEmbeds.shownPath(
            LockedNoteName.isLocked(VaultPath.name(of: path))
                ? String(path.dropLast(Vault.lockedSuffix.count)) : path)
        let writer: OpenNote.GuardedWriter = { text, _ in
            let url = try vault.url(for: path)
            switch Self.kind(of: url) {
            case .file:
                // An error of the read is an error of the write, not a note that is gone.
                if !state.matches(try Data(contentsOf: url)) { throw VaultError.conflict(path) }
            case .missing:
                // A note that is gone is written again, as a plain note is, unless an ordinary note took its place.
                let isLockedName = !OpenNote.lockedSuffix(of: path).isEmpty
                let plain = String(path.dropLast(Vault.lockedSuffix.count))
                if isLockedName, Self.kind(of: try vault.url(for: plain)) != .missing {
                    throw VaultError.conflict(path)
                }
            case .other:
                throw VaultError.invalidPath(path)
            }
            let normalized = NoteText.normalized(text, at: shown)
            // The note keeps the BOM and line endings of the plain text that was read or written last (issue 252).
            let plain = NoteText.stored(text, like: state.plain, at: shown)
            let encrypted = try LockedFile.encrypt(plain, to: key)
            try encrypted.write(to: url, options: .atomic)
            state.set(encrypted, plain: plain)
            return normalized
        }
        let reader: OpenNote.DiskReader = {
            let url = try vault.url(for: path)
            // The note was unlocked elsewhere: what is in its place now is the ordinary note.
            if Self.kind(of: url) == .missing, !OpenNote.lockedSuffix(of: path).isEmpty {
                return OpenNote.DiskRead(try vault.readNote(at: String(path.dropLast(Vault.lockedSuffix.count))))
            }
            let data = try Data(contentsOf: url)
            // The session is asked for now and not kept: an editor that outlives the lock holds no private key.
            guard let unlocked = sessions.current, !vault.isInClosedJournal(path) else {
                throw LockError.io("the notes are locked")
            }
            let plain = try unlocked.decrypt(data)
            guard let text = NoteText.decode(plain) else { throw VaultError.notUTF8(path) }
            // Off the main thread: the state the writer checks against moves only when the editor takes this
            // version in (`adopt`, main actor), never here, or a write could pass against a version nobody saw.
            return OpenNote.DiskRead(text, adopt: { state.set(data, plain: plain) })
        }
        // The copy of a note that is closed with a conflict is encrypted too, never a readable file.
        let copy: OpenNote.CopyWriter = { text, copyPath in
            let encrypted = try LockedFile.encrypt(Data(text.utf8), to: key)
            try vault.createFile(encrypted, at: copyPath)
        }
        return OpenNote.Access(writer: writer, reader: reader, copy: copy)
    }

    /// Writes a copy of a plain note that was locked elsewhere meanwhile: encrypted to the public key (no unlock
    /// needed), never replacing a file. `nil` when the vault has no key.
    func lockedCopyWriter() -> OpenNote.CopyWriter? {
        guard let key = try? locks.publicKey() else { return nil }
        let vault = vault
        return { text, copyPath in
            try vault.createFile(try LockedFile.encrypt(Data(text.utf8), to: key), at: copyPath)
        }
    }

    private enum FileState { case missing, file, other }

    /// What is at `url` now, without following a link: nothing, a regular file, or something else (a folder, a link).
    private nonisolated static func kind(of url: URL) -> FileState {
        var info = stat()
        if lstat(url.path, &info) != 0 { return errno == ENOENT ? .missing : .other }
        return info.st_mode & S_IFMT == S_IFREG ? .file : .other
    }

    // MARK: - Automatic locking

    /// Before the key leaves the memory: saves the open locked note and drops its text. `false`: the note could not
    /// be saved, so it stays open (nothing typed is lost).
    func prepareToLock() -> Bool {
        if let open = openNote, isLockedPath(open.path) {
            guard saveBeforeLocking(open) else { return false }
            let path = open.path
            noteTask?.cancel()
            closeOpenNote()
            note = .locked(path: path)
        } else if case .loading(let path) = note, isLockedPath(path) {
            noteTask?.cancel()
            note = .locked(path: path)
        }
        return true
    }

    /// Writes the text of an editor that is about to be dropped; `false` when it is not on the disk and has to stay.
    func saveBeforeLocking(_ open: OpenNote) -> Bool {
        // An unresolved conflict keeps the file as it is; the editor must stay to settle it.
        if open.isDirty && open.conflict != nil { return false }
        open.flushNow()
        if case .failed = open.status { return false }
        // The file was changed by somebody else: the typed text is not written and has to stay in the editor.
        return !(open.isDirty && (open.conflict != nil || open.writeBlocked))
    }

    /// Connects the lock model of the window with what the window has open.
    func followLocks() {
        locks.willLock = { [weak self] in self?.mayLockNotes() ?? true }
        locks.didUnlock = { [weak self] in self?.notesDidUnlock() }
        locks.didLock = { [weak self] in self?.closeJournalsAfterLock() }
        locks.didTick = { [weak self] in self?.lockDidTick() }
    }

    func notesDidUnlock() {
        // Unlocked again while unlocked (a reset of the password): what is shown is not dropped yet.
        if items.closedJournals == nil { items.closedJournals = vault.closedJournals() }
        if case .locked(let path) = note { loadNote(path) }
        // A transition that could not be finished without the key (docs/16, journal).
        if !lockJournal.pending().isEmpty { Task { await recoverLockTransitions() } }
    }

    /// ⌘L: locks all locked notes of the vault (the key leaves the memory). `false` when the open note could not
    /// be saved. In a window that is locked already it tries again to close the journals that stayed open because
    /// another window could not save their text.
    @discardableResult
    public func lockNotes() -> Bool {
        let wasUnlocked = locks.state == .unlocked
        guard locks.lock() else { return false }
        if !wasUnlocked { closeJournalsAfterLock() }
        return true
    }

    // MARK: - Locked folders

    /// Reads the marks of the locked folders again (another device or `n62` may have changed them).
    func refreshLockedFolders() {
        let marked = Set(LockedFolderStorage(vaultRoot: vault.rootURL).paths())
        if marked != lockedFolders { lockedFolders = marked }
    }

    /// The locked folders, read from the disk now.
    var markedFolders: Set<String> {
        refreshLockedFolders()
        return lockedFolders
    }

    /// Whether notes created in `folder` are locked.
    public func isInLockedFolder(_ folder: String) -> Bool {
        LockedFolderStorage.isLocked(folder: folder, among: lockedFolders)
    }

    /// What a new note in `folder` needs: `.some(nil)` for a plain folder, the public key for a locked one, `nil`
    /// when the folder is locked but the keys cannot be read (nothing may be written as plain text then).
    func keyForNewNote(in folder: String) -> LockPublicKey?? {
        refreshLockedFolders()
        guard isInLockedFolder(folder) else { return .some(nil) }
        locks.refresh()
        guard let key = try? locks.publicKey(), key.suite.isSupportedHere else { return nil }
        return .some(key)
    }

    /// The marks follow a renamed or moved folder.
    /// The new mark is written first and the old one removed after it; a folder whose mark could not be written
    /// keeps the old one and is returned (it is not protected at its new place).
    @discardableResult
    func remapLockedFolders(_ moves: [(from: String, to: String)]) -> [String] {
        vault.journalGate.move(moves)
        let storage = LockedFolderStorage(vaultRoot: vault.rootURL)
        var failed: [String] = []
        // Marks another window or a synchronization added since the last refresh move too.
        refreshLockedFolders()
        for folder in lockedFolders {
            let target = Self.moved(folder, by: moves)
            guard target != folder else { continue }
            do {
                try storage.mark(target)
                try storage.unmark(folder)
            } catch {
                failed.append(target)
            }
        }
        refreshLockedFolders()
        return failed
    }

    // MARK: - Locking notes

    /// Encrypts a note: `Note.md` becomes `Note.md.n62lock`. Needs no password (the public key is enough), but the
    /// vault must have keys (``VaultLockModel/setUp(password:withRecovery:)``).
    ///
    /// The attachments the note links to are encrypted too (docs/16). `shared` says what happens to the ones that
    /// other notes link to as well; ask with ``attachmentPlan(forLocking:)`` first. The report tells which
    /// attachments could not be protected.
    @discardableResult
    public func lockNote(
        _ path: String, sharedAttachments shared: SharedAttachmentChoice = .copy
    ) async throws -> AttachmentProtectionReport {
        let result = try await lockNotes(at: [path], shared: shared)
        if let failure = result.failures.first { throw failure.reason }
        return result.attachments
    }

    /// Locks every note in a folder (and its subfolders). Notes that fail are reported, the others are locked.
    public func lockFolder(
        _ path: String, sharedAttachments shared: SharedAttachmentChoice = .copy
    ) async throws -> FolderLockResult {
        guard let folder = root.item(at: path), folder.isFolder else { throw NoteLockFailure.notAvailable(path) }
        let notes = Self.plainNotePaths(in: folder)
        // Before anything changes: the keys must be readable and their suite usable on this device.
        _ = try requireUsableKey()
        return try await markAndLock(folder: path, notes: notes, shared: shared)
    }

    private static func plainNotePaths(in item: TreeItem) -> [String] {
        item.children.flatMap { child -> [String] in
            if child.isFolder { return plainNotePaths(in: child) }
            return child.kind == .note && !child.isLocked ? [child.id] : []
        }
    }

    /// The notes and folders that are protected by a password now (paths of the locked notes and `folder:` marks).
    /// A note that becomes protected adds an element; locking or unlocking the session changes nothing here. The agent
    /// panel compares it with the one from when its conversation began (docs/16: the text of a locked note is never
    /// sent to an agent).
    public var protectedPaths: Set<String> {
        Set(Self.lockedNotePaths(in: root)).union(lockedFolders.map { "folder:" + $0 })
    }

    private static func lockedNotePaths(in item: TreeItem) -> [String] {
        item.children.flatMap { child -> [String] in
            if child.isFolder { return lockedNotePaths(in: child) }
            return child.isLocked ? [child.id] : []
        }
    }

    /// The primary public key, or why locking cannot start. Always the first step of an action that locks, never after a change.
    private func requireUsableKey() throws -> LockPublicKey {
        locks.refresh()
        guard locks.state != .notConfigured else { throw NoteLockFailure.notConfigured }
        let key: LockPublicKey
        do { key = try locks.publicKey() } catch { throw NoteLockFailure.failed("the lock keys cannot be read") }
        guard key.suite.isSupportedHere else { throw NoteLockFailure.hybridUnsupported }
        return key
    }

    /// A locked file wrapped with the hybrid suite cannot be opened on a device without it. Checked before unlocking for good
    /// changes anything (marks, the open note); only needed (and only reads files) where the hybrid suite is missing.
    private func requireSupportedSuites(of paths: [String]) throws {
        guard !LockKeySuite.hybrid.isSupportedHere else { return }
        for path in paths {
            guard let url = try? vault.url(for: path), let data = try? Data(contentsOf: url) else { continue }
            if (try? LockedFile.suite(of: data)) == .hybrid { throw NoteLockFailure.hybridUnsupported }
        }
    }

    /// `lockSession`: the whole session locks afterwards (docs/16), so the locked text does not stay on the screen.
    func lockNotes(
        at paths: [String], lockSession: Bool = true, shared: SharedAttachmentChoice = .copy, files: [String] = []
    ) async throws -> FolderLockResult {
        for path in paths {
            guard let item = root.item(at: path), item.kind == .note, !item.isLocked else {
                throw NoteLockFailure.notAvailable(path)
            }
        }
        // First step, before any state changes (closing notes, marks, the observers of the protection): the keys are
        // readable and their suite works on this device. A hybrid key on a system without X-Wing refuses here, so the
        // agent history and the open note stay as they are.
        let key = try requireUsableKey()
        await locks.recovery?.value  // the leftovers of an earlier run are settled before anything is planned
        // Before the open note is closed: a refusal must leave it open.
        try settleClosedNotes(in: paths)
        let reopened = try closeOpenNote(in: paths)
        // What other places keep of these notes (the agent history) is protected before the first file is encrypted,
        // and only once nothing can refuse the locking any more but the person (who may be asked about the
        // conversations that cannot be encrypted).
        try await protectHistory(of: paths, reopening: reopened)
        for observer in observers.protection.values { observer(paths) }
        // Until the plain files are gone nothing may open or write them (a late autosave would bring one back); each
        // window releases only its own hold.
        let locking = Set(paths.map(VaultPath.normalized))
        let vault = vault
        vault.lockGate.begin(locking)
        let tree = root
        let device = lockDeviceID
        let unlocked = locks.currentSession
        // The attachments are looked at on the saved notes, off the main thread.
        let plan = await OffMain.job {
            AttachmentProtection.planLocking(vault: vault, tree: tree, notes: paths, files: files, session: unlocked)
        }.value
        let names = shared == .copy ? copyNames(for: plan) : [:]
        // An attachment that only these notes use is encrypted and removed: its editor (a diagram file) is settled
        // first, as the editor of a note is, so that its text is not written as a readable copy afterwards.
        let attachmentEditor: String?
        do {
            try settleClosedNotes(in: plan.exclusive)
            attachmentEditor = try await closeAndProtectHistory(ofAttachments: plan.exclusive)
        } catch {
            vault.lockGate.end(locking)
            if let reopened { startOpening(reopened) }  // nothing was changed
            throw error
        }
        let held = holdExclusiveAttachments(of: plan, besides: locking)
        let job = await runningTransition {
            await OffMain.job {
                vault.lockGate.waitForWriters(of: held)  // writes that began earlier finish first
                return Self.runLock(
                    LockJobInput(
                        vault: vault, tree: tree, paths: paths, plan: plan, choice: shared, copyNames: names, key: key,
                        session: unlocked, device: device))
            }.value
        }
        vault.lockGate.end(held)
        scrubWanted = true
        guard case .done(let outcomes, let attachments) = job else {
            if let reopened { startOpening(reopened) }  // nothing was changed
            if let attachmentEditor { startOpening(attachmentEditor) }
            throw NoteLockFailure.failed("the transition journal cannot be written")
        }
        return await finish(
            outcomes, attachments: attachments, reopen: reopened ?? attachmentEditor, lockSession: lockSession)
    }

    /// Makes a locked note a plain note again: `Note.md.n62lock` becomes `Note.md`. Needs the unlocked key.
    /// The attachments only this note uses are decrypted again; the report tells which could not be.
    @discardableResult
    public func unlockNotePermanently(_ path: String) async throws -> AttachmentProtectionReport {
        let result = try await unlockNotes(at: [path])
        if let failure = result.failures.first { throw failure.reason }
        return result.attachments
    }

    /// Unlocks every locked note in a folder for good.
    public func unlockFolderPermanently(_ path: String) async throws -> FolderLockResult {
        guard let folder = root.item(at: path), folder.isFolder else { throw NoteLockFailure.notAvailable(path) }
        guard locks.currentSession != nil else {
            throw locks.state == .notConfigured ? NoteLockFailure.notConfigured : NoteLockFailure.notUnlocked
        }
        // Nothing of a closed journal is written readable: it is opened first.
        guard !vault.touchesClosedJournal(path) else { throw NoteLockFailure.notUnlocked }
        try requireSupportedSuites(of: Self.lockedNotePaths(in: folder))
        // Unlocking for good removes the mark: new notes in the folder are plain again.
        let wasMarked = markedFolders.contains(path)
        let journals = vault.protectedJournals(touching: path)
        do { try LockedFolderStorage(vaultRoot: vault.rootURL).unmark(path) } catch {
            throw NoteLockFailure.failed("the mark of the locked folder cannot be removed")
        }
        refreshLockedFolders()
        do {
            return try await unlockNotes(at: Self.lockedNotePaths(in: folder), folder: path, journals: journals)
        } catch NoteLockFailure.notUnlocked where wasMarked {
            // A journal in the folder closed meanwhile and nothing was decrypted: the folder stays protected.
            try? LockedFolderStorage(vaultRoot: vault.rootURL).mark(path)
            refreshLockedFolders()
            throw NoteLockFailure.notUnlocked
        }
    }

    /// `journals`: the open journals of the notes that were protected before the mark of `folder` was removed.
    private func unlockNotes(
        at paths: [String], folder: String? = nil, journals: [String] = []
    ) async throws -> FolderLockResult {
        for path in paths {
            guard let item = root.item(at: path), item.isLocked else { throw NoteLockFailure.notAvailable(path) }
        }
        guard let unlocked = locks.currentSession else {
            throw locks.state == .notConfigured ? NoteLockFailure.notConfigured : NoteLockFailure.notUnlocked
        }
        guard !vault.isAnyInClosedJournal(paths) else { throw NoteLockFailure.notUnlocked }
        try requireSupportedSuites(of: paths)
        await locks.recovery?.value
        let reopened = try closeOpenNote(in: paths)
        let vault = vault
        let tree = root
        let device = lockDeviceID
        // Which attachments only these notes use is read while the notes are still encrypted.
        let release = await OffMain.job {
            AttachmentProtection.planRelease(vault: vault, tree: tree, notes: paths, session: unlocked, folder: folder)
        }.value
        // The editor of a file that is decrypted is settled first, as the editor of a note is.
        let sourceEditor: String?
        do {
            try settleClosedNotes(in: release.release)
            sourceEditor = try closeOpenNote(in: release.release)
        } catch {
            if let reopened { startOpening(reopened) }  // nothing was changed
            throw error
        }
        let job = await runningTransition {
            await holdingOpenJournals(journals, of: paths) {
                await OffMain.job {
                    Self.runUnlock(
                        UnlockJobInput(
                            vault: vault, paths: paths, release: release.release, owners: release.owners,
                            issues: release.issues, session: unlocked, device: device))
                }.value
            }
        }
        guard let job else {
            if let reopen = reopened ?? sourceEditor { startOpening(reopen) }  // nothing was changed
            throw NoteLockFailure.notUnlocked
        }
        guard case .done(let outcomes, let attachments) = job else {
            if let reopen = reopened ?? sourceEditor { startOpening(reopen) }  // nothing was changed
            throw NoteLockFailure.failed("the transition journal cannot be written")
        }
        return await finish(
            outcomes, attachments: attachments, reopen: reopened ?? sourceEditor, released: release.release)
    }

    /// Closes the open note when it is one of `paths` (its unsaved changes are written first). Returns it, to be
    /// opened again after the change.
    func closeOpenNote(in paths: [String]) throws -> String? {
        guard let open = openNote,
            paths.contains(where: { VaultPath.normalized($0) == VaultPath.normalized(open.path) })
        else { return nil }
        if open.isDirty && (open.conflict != nil || open.writeBlocked) { throw NoteLockFailure.conflict(open.path) }
        open.flushNow()
        if case .failed = open.status { throw NoteLockFailure.failed("the open note could not be saved") }
        // The save found the file changed by somebody else (the watcher has not reported it yet): the typed text is
        // not written, and no readable copy of it may be made while the note is being locked.
        if open.isDirty && (open.conflict != nil || open.writeBlocked) { throw NoteLockFailure.conflict(open.path) }
        let path = open.path
        noteTask?.cancel()
        closeOpenNote()
        note = .none
        return path
    }

    /// Notes of `paths` that were closed with a failed write are written (or the locking is refused): their retry
    /// would otherwise write the plain file after it was replaced.
    func settleClosedNotes(in paths: [String]) throws {
        let keys = Set(paths.map(VaultPath.normalized))
        let kept = unsavedClosedNotes.filter { keys.contains(VaultPath.normalized($0.path)) }
        for note in kept {
            note.flushNow()
            if note.isDirty && (note.conflict != nil || note.writeBlocked) { throw NoteLockFailure.conflict(note.path) }
            if note.isDirty { throw NoteLockFailure.failed("the text of a closed note could not be saved") }
        }
        unsavedClosedNotes.removeAll { !$0.isDirty }
    }

    func finish(
        _ outcomes: [(String, NoteLockOutcome)], attachments: AttachmentProtectionReport, reopen: String?,
        lockSession: Bool = false, released: [String] = []
    ) async -> FolderLockResult {
        var result = FolderLockResult()
        result.attachments = attachments
        var renamed: [String: String] = [:]
        for (path, outcome) in outcomes {
            switch outcome {
            case .success(let newPath):
                result.succeeded.append(newPath)
                renamed[VaultPath.normalized(path)] = newPath
                for index in tabs.indices { tabs[index].history.replacePath(path, with: newPath) }
                remapFavorites([(from: path, to: newPath)])
                if selection.map({ VaultPath.normalized($0) == VaultPath.normalized(path) }) == true {
                    selection = newPath
                }
            case .failure(let reason):
                result.failures.append(.init(path: path, reason: reason))
            }
        }
        mergeDuplicateTabs()
        await reload()
        for (path, plain) in followReleased(released) { renamed[VaultPath.normalized(path)] = plain }
        await forgetSavedVersionsOfLockedNotes()  // also of the attachments that were encrypted with the notes
        // Before the note is opened again (it shows the lock screen, not its text), also when nothing was converted.
        if lockSession { locks.lock() }
        if let reopen {
            // The note that was open: its new file (or the old one when it failed) is shown again. An attachment
            // that was encrypted is shown as the protected file it is now.
            let protected = attachments.moved[reopen] ?? reopen + Vault.lockedSuffix
            if attachments.protected.contains(protected) {
                select(protected)
            } else {
                startOpening(renamed[VaultPath.normalized(reopen)] ?? reopen, continuing: true)
            }
        }
        persistWorkspace()
        return result
    }
}
