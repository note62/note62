import Foundation
@_spi(Testing) import LockKit
import Testing
import VaultKit

@testable import SharedUI

/// A save that finds the file changed by somebody else (issue 223) while notes are locked, unlocked or closed: the
/// typed text is never written over the other version, never lands in a readable copy of a note that is being locked,
/// and is never lost silently. The watcher is made so slow that it reports nothing in time.
@MainActor
@Suite struct LockedNotesConflictTests {
    private func localCopies(_ folder: TempFolder) throws -> [String] {
        try FileManager.default.subpathsOfDirectory(atPath: folder.url.path).filter { $0.contains("local copy") }
    }

    private func unlockedSession(_ folder: TempFolder, lockFirst: Bool) async throws -> VaultSession {
        let session = try await makeLockSession(
            folder, services: lockServices(), pollInterval: 3600, autosave: .seconds(3600))
        _ = try await session.locks.setUp(password: "pw", withRecovery: false)
        if lockFirst {
            try await session.lockNote("Secret.md")
            try await session.locks.unlock(password: "pw")
        }
        return session
    }

    private func openLocked(_ session: VaultSession) async throws -> (OpenNote, FakeBuffer) {
        session.open("Secret.md.n62lock")
        #expect(await eventually { session.openNote != nil })
        let note = try #require(session.openNote)
        let buffer = FakeBuffer()
        note.editor.attach(buffer)
        return (note, buffer)
    }

    /// Replaces the locked file as another device would; returns the bytes.
    private func replaceLocked(_ session: VaultSession, _ folder: TempFolder, _ text: String) throws -> Data {
        let encrypted = try LockedFile.encrypt(Data(text.utf8), to: try session.locks.publicKey())
        try encrypted.write(to: folder.url.appendingPathComponent("Secret.md.n62lock"), options: .atomic)
        return encrypted
    }

    // MARK: - Locking and unlocking with a change nobody has reported

    @Test(.timeLimit(.minutes(1)))
    func lockingANoteWhoseFileChangedUnnoticedIsRefusedAndMakesNoReadableCopy() async throws {
        let folder = try lockNotesFolder()
        let session = try await unlockedSession(folder, lockFirst: false)
        defer { session.stop() }
        let (note, buffer) = try #require(await openForEditing(session, "Secret.md"))
        buffer.type("zmena-z-editoru\n", in: note)
        try folder.replaceByRename("Secret.md", "# Secret\n\nprepsano jinym programem\n")

        await #expect(throws: NoteLockFailure.conflict("Secret.md")) { try await session.lockNote("Secret.md") }
        #expect(try localCopies(folder).isEmpty)
        #expect(!folder.exists("Secret.md.n62lock"))
        #expect(try folder.readText("Secret.md") == "# Secret\n\nprepsano jinym programem\n")
        #expect(note.conflict != nil)
        #expect(note.isDirty)
    }

    @Test(.timeLimit(.minutes(1)))
    func unlockingANoteForGoodWhoseFileChangedUnnoticedIsRefusedAndWritesNoPlainFile() async throws {
        let folder = try lockNotesFolder()
        let session = try await unlockedSession(folder, lockFirst: true)
        defer { session.stop() }
        let (note, buffer) = try await openLocked(session)
        buffer.type("zmena-z-editoru\n", in: note)
        let theirs = try replaceLocked(session, folder, "# Secret\n\nz jineho zarizeni\n")

        await #expect(throws: NoteLockFailure.conflict("Secret.md.n62lock")) {
            try await session.unlockNotePermanently("Secret.md.n62lock")
        }
        #expect(!folder.exists("Secret.md"))
        #expect(try localCopies(folder).isEmpty)
        #expect(try fileBytes(folder, "Secret.md.n62lock") == theirs)
        #expect(note.isDirty)
        #expect(note.conflict != nil)
    }

    /// A note that was closed with a failed write is written before its folder is locked; when the file has changed
    /// meanwhile, the locking of the folder is refused with the conflict as the reason, and the note that is open
    /// stays open.
    @Test(.timeLimit(.minutes(1)))
    func lockingAFolderRefusesAClosedNoteWhoseFileChangedMeanwhileAndKeepsTheOpenNote() async throws {
        let folder = try lockNotesFolder()
        // No autosave of its own: the typed text stays unsaved until the test closes the note.
        let session = try await makeLockSession(folder, services: lockServices(), autosave: .seconds(3600))
        defer { session.stop() }
        _ = try await session.locks.setUp(password: "pw", withRecovery: false)
        session.select("Private/One.md")
        #expect(await eventually { session.openNote?.path == "Private/One.md" })
        let note = try #require(session.openNote)
        let buffer = FakeBuffer()
        note.editor.attach(buffer)
        try folder.remove("Private")
        try folder.write("Private", "in the way")
        buffer.type(" late", in: note)
        session.select("Public.md")
        #expect(await eventually { session.openNote?.path == "Public.md" })
        #expect(session.unsavedClosedNotes.count == 1)
        // The tree takes in the file first: otherwise it still has the notes from the start, the wait for the folder
        // below passes at once and the batch of the file comes after the note is open (issue 1105).
        #expect(await eventually { session.root.item(at: "Private/One.md") == nil })
        try folder.remove("Private")
        try folder.write("Private/One.md", "# One\n\nchanged by another program\n")
        try folder.write("Private/Deep/Two.md", "# Two\n\n\(secret)\n")
        #expect(await eventually { session.root.item(at: "Private/Deep/Two.md")?.kind == .note })
        session.select("Private/Deep/Two.md")
        #expect(await eventually { session.openNote?.path == "Private/Deep/Two.md" })

        await #expect(throws: NoteLockFailure.conflict("Private/One.md")) {
            _ = try await session.lockFolder("Private")
        }
        #expect(session.openNote?.path == "Private/Deep/Two.md")
        #expect(session.note.path == "Private/Deep/Two.md")
        #expect(!folder.exists("Private/One.md.n62lock"))
        #expect(try folder.readText("Private/One.md") == "# One\n\nchanged by another program\n")
        #expect(session.unsavedClosedNotes.count == 1)
        withExtendedLifetime(buffer) {}
    }

    // MARK: - Closing a locked note with a conflict

    @Test(.timeLimit(.minutes(1)))
    func closingALockedNoteWithAConflictKeepsTheTextInAnEncryptedCopyOnly() async throws {
        let folder = try lockNotesFolder()
        let session = try await unlockedSession(folder, lockFirst: true)
        defer { session.stop() }
        let (note, buffer) = try await openLocked(session)
        buffer.type("zmena-z-editoru\n", in: note)
        let theirs = try replaceLocked(session, folder, "# Secret\n\nz jineho zarizeni\n")

        #expect(note.close())
        #expect(try fileBytes(folder, "Secret.md.n62lock") == theirs)
        #expect(try localCopies(folder) == ["Secret (local copy).md.n62lock"])
        let copy = try fileBytes(folder, "Secret (local copy).md.n62lock")
        #expect(!dataContains(copy, "zmena-z-editoru"))
        let plain = try #require(session.locks.currentSession).decrypt(copy)
        #expect(dataContains(plain, "zmena-z-editoru"))
    }

    @Test(.timeLimit(.minutes(1)))
    func stoppingTheSessionKeepsTheTextOfALockedNoteInAnEncryptedCopy() async throws {
        let folder = try lockNotesFolder()
        let session = try await unlockedSession(folder, lockFirst: true)
        let (note, buffer) = try await openLocked(session)
        buffer.type("zmena-z-editoru\n", in: note)
        _ = try replaceLocked(session, folder, "# Secret\n\nz jineho zarizeni\n")
        let key = try #require(session.locks.currentSession)
        session.stop()
        #expect(try localCopies(folder) == ["Secret (local copy).md.n62lock"])
        let plain = try key.decrypt(try fileBytes(folder, "Secret (local copy).md.n62lock"))
        #expect(dataContains(plain, "zmena-z-editoru"))
    }

    // MARK: - What is in the place of a locked note

    @Test(.timeLimit(.minutes(1)))
    func anOrdinaryNoteInThePlaceOfALockedOneIsNotGivenALockedFileBesideIt() async throws {
        let folder = try lockNotesFolder()
        let session = try await unlockedSession(folder, lockFirst: true)
        defer { session.stop() }
        let (note, buffer) = try await openLocked(session)
        buffer.type("zmena-z-editoru\n", in: note)
        try folder.remove("Secret.md.n62lock")
        try folder.write("Secret.md", "# Secret\n\nobycejna poznamka\n")

        note.flushNow()
        #expect(!folder.exists("Secret.md.n62lock"))
        #expect(try folder.readText("Secret.md") == "# Secret\n\nobycejna poznamka\n")
        #expect(note.isDirty)
    }

    /// Something that is not a regular file in the place of a locked note is an error of the write, not a note that
    /// is gone: a link is not followed or replaced, and a folder is not taken for a missing file.
    @Test(.timeLimit(.minutes(1)))
    func aLinkOrAFolderInThePlaceOfALockedNoteIsAnErrorOfTheWriteAndStaysAsItIs() async throws {
        let folder = try lockNotesFolder()
        let session = try await unlockedSession(folder, lockFirst: true)
        defer { session.stop() }
        let access = VaultSession.lockedAccess(
            vault: session.vault, path: "Secret.md.n62lock", key: try session.locks.publicKey(),
            sessions: session.locks.sessionHolder,
            state: LockedFileState(try fileBytes(folder, "Secret.md.n62lock"), plain: nil))
        let target = folder.url.appendingPathComponent("Secret.md.n62lock")

        // The same bytes behind a link: it is neither followed nor replaced.
        let bytes = try fileBytes(folder, "Secret.md.n62lock")
        try folder.remove("Secret.md.n62lock")
        try bytes.write(to: folder.absolute("Elsewhere.bin"))
        try FileManager.default.createSymbolicLink(at: target, withDestinationURL: folder.absolute("Elsewhere.bin"))
        #expect(throws: VaultError.symbolicLink("Secret.md.n62lock")) { try access.writer("text\n", "") }
        #expect((try? FileManager.default.destinationOfSymbolicLink(atPath: target.path)) != nil)

        try folder.remove("Secret.md.n62lock")
        try folder.makeFolder("Secret.md.n62lock")
        #expect(throws: VaultError.invalidPath("Secret.md.n62lock")) { try access.writer("text\n", "") }
        var isFolder: ObjCBool = false
        #expect(FileManager.default.fileExists(atPath: target.path, isDirectory: &isFolder))
        #expect(isFolder.boolValue)
    }

    /// The check for an ordinary note in the place of a locked one does not depend on the case of the extension.
    @Test(.timeLimit(.minutes(1)))
    func anOrdinaryNoteBesideALockedNameWithAnotherCaseIsAConflict() async throws {
        let folder = try lockNotesFolder()
        let session = try await unlockedSession(folder, lockFirst: false)
        defer { session.stop() }
        try folder.write("Z.md", "# Z\n")
        let access = VaultSession.lockedAccess(
            vault: session.vault, path: "Z.md.N62LOCK", key: try session.locks.publicKey(),
            sessions: session.locks.sessionHolder, state: LockedFileState(Data(), plain: nil))
        #expect(throws: VaultError.conflict("Z.md.N62LOCK")) { try access.writer("text\n", "") }
        #expect(!folder.exists("Z.md.N62LOCK"))
        #expect(OpenNote.lockedSuffix(of: "A/X.md.N62LOCK") == ".N62LOCK")
        #expect(OpenNote.lockedSuffix(of: "A/X.md.n62lock") == ".n62lock")
        #expect(OpenNote.lockedSuffix(of: "A/X.md").isEmpty)
    }

    /// An editor kept for later (its closing write failed) must not keep the keys: after the lock its reader
    /// decrypts nothing, whatever it captured.
    @Test(.timeLimit(.minutes(1)))
    func aKeptEditorCannotDecryptAfterTheVaultIsLocked() async throws {
        let folder = try lockNotesFolder()
        let session = try await unlockedSession(folder, lockFirst: true)
        defer { session.stop() }
        let access = VaultSession.lockedAccess(
            vault: session.vault, path: "Secret.md.n62lock", key: try session.locks.publicKey(),
            sessions: session.locks.sessionHolder,
            state: LockedFileState(try fileBytes(folder, "Secret.md.n62lock"), plain: nil))
        #expect(try access.reader().text.isEmpty == false)
        #expect(session.locks.lock())
        #expect(session.locks.sessionHolder.current == nil)
        #expect(throws: LockError.self) { try access.reader() }
        #expect(session.conflictEnvironment().decrypt() == nil)
    }

    /// A refused autosave starts a read of the file off the main thread. The read must not move what the writer checks
    /// against: a close or a flush before the editor has the result would pass against a version nobody saw and
    /// replace the other device's file without a conflict and without a copy.
    @Test(.timeLimit(.minutes(1)))
    func aReadInFlightDoesNotLetAFlushOverwriteTheOtherVersion() async throws {
        let folder = try lockNotesFolder()
        let session = try await unlockedSession(folder, lockFirst: true)
        defer { session.stop() }
        let (note, buffer) = try await openLocked(session)
        let real = VaultSession.lockedAccess(
            vault: session.vault, path: "Secret.md.n62lock", key: try session.locks.publicKey(),
            sessions: session.locks.sessionHolder,
            state: LockedFileState(try fileBytes(folder, "Secret.md.n62lock"), plain: nil))
        let started = DispatchSemaphore(value: 0)
        let gate = DispatchSemaphore(value: 0)
        let delayed = DelayOnce()
        note.use(
            OpenNote.Access(
                writer: real.writer,
                reader: {
                    let read = try real.reader()
                    if delayed.first() {
                        started.signal()
                        gate.wait()
                    }
                    return read
                }, copy: real.copy))
        buffer.type("moje\n", in: note)
        let theirs = try replaceLocked(session, folder, "# Secret\n\ncizi zmena\n")
        note.saveNow()
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            DispatchQueue.global().async {
                started.wait()
                done.resume()
            }
        }

        note.flushNow()
        #expect(try fileBytes(folder, "Secret.md.n62lock") == theirs)
        #expect(note.isDirty)
        gate.signal()
        #expect(note.close())
        #expect(try fileBytes(folder, "Secret.md.n62lock") == theirs)
        #expect(try localCopies(folder).count == 1)
    }

    /// An autosave stored its text and its completion waits on the main thread; a flush then finds the file replaced
    /// by another device and opens a conflict. The late completion of the older save must not clear what the conflict
    /// needs to adopt the other version, or `keepLocal` would not move the writer and the conflict would come back.
    @Test(.timeLimit(.minutes(1)))
    func anOvertakenSaveDoesNotClearTheAdoptionOfALaterConflict() async throws {
        let folder = try lockNotesFolder()
        let session = try await unlockedSession(folder, lockFirst: true)
        defer { session.stop() }
        let (note, buffer) = try await openLocked(session)
        let real = VaultSession.lockedAccess(
            vault: session.vault, path: "Secret.md.n62lock", key: try session.locks.publicKey(),
            sessions: session.locks.sessionHolder,
            state: LockedFileState(try fileBytes(folder, "Secret.md.n62lock"), plain: nil))
        let stored = DispatchSemaphore(value: 0)
        note.use(
            OpenNote.Access(
                writer: { text, expected in
                    let written = try real.writer(text, expected)
                    stored.signal()
                    return written
                }, reader: real.reader, copy: real.copy))
        buffer.type("prvni\n", in: note)
        note.saveNow()
        // Blocks the main thread until the write is on the disk: its completion cannot run before this test yields.
        blockUntilSignaled(stored)
        _ = try replaceLocked(session, folder, "# Secret\n\ncizi zmena\n")
        buffer.type("druhy\n", in: note)
        note.flushNow()
        #expect(note.conflict != nil)

        // The completion of the first save runs now, after the conflict was opened.
        for _ in 0..<50 { await Task.yield() }
        note.resolveConflict(.keepLocal)
        note.saveNow()
        #expect(await eventually { !note.isDirty && note.status == .saved })
        #expect(note.conflict == nil)
        let plain = try #require(session.locks.currentSession).decrypt(try fileBytes(folder, "Secret.md.n62lock"))
        #expect(dataContains(plain, "druhy"))
    }

    // MARK: - A plain note that was locked elsewhere while it has unsaved text

    /// Another device locked `Secret.md` (the file became `Secret.md.n62lock`) while the editor holds typed text. The
    /// guarded write refuses to bring the readable note back, and the copy at the end of the session must not be
    /// a readable file either: the text goes to an encrypted copy.
    @Test(.timeLimit(.minutes(1)))
    func aPlainNoteLockedElsewhereKeepsItsTextInAnEncryptedCopyOnly() async throws {
        let folder = try lockNotesFolder()
        let session = try await unlockedSession(folder, lockFirst: false)
        let (note, buffer) = try #require(await openForEditing(session, "Secret.md"))
        buffer.type("zmena-z-editoru\n", in: note)
        let theirs = try LockedFile.encrypt(Data("# Secret\n\nzamceno jinde\n".utf8), to: try session.locks.publicKey())
        try folder.remove("Secret.md")
        try theirs.write(to: folder.absolute("Secret.md.n62lock"), options: .atomic)
        let key = try #require(session.locks.currentSession)

        session.stop()
        #expect(!folder.exists("Secret.md"))
        #expect(try fileBytes(folder, "Secret.md.n62lock") == theirs)
        #expect(try localCopies(folder) == ["Secret (local copy).md.n62lock"])
        #expect(filesContaining("zmena-z-editoru", below: folder.url).isEmpty)
        let plain = try key.decrypt(try fileBytes(folder, "Secret (local copy).md.n62lock"))
        #expect(dataContains(plain, "zmena-z-editoru"))
    }

    /// The same without a key to encrypt with: nothing readable is created and the note is not reported as closed, so
    /// the text stays in the editor.
    @Test(.timeLimit(.minutes(1)))
    func aPlainNoteLockedElsewhereWithoutAKeyWritesNoReadableCopy() async throws {
        let folder = try lockNotesFolder()
        let session = try await makeLockSession(
            folder, services: lockServices(), pollInterval: 3600, autosave: .seconds(3600))
        defer { session.stop() }
        let (note, buffer) = try #require(await openForEditing(session, "Secret.md"))
        buffer.type("zmena-z-editoru\n", in: note)
        try folder.remove("Secret.md")
        try Data("encrypted elsewhere".utf8).write(to: folder.absolute("Secret.md.n62lock"))

        #expect(!note.close(finally: true))
        #expect(note.isDirty)
        #expect(!folder.exists("Secret.md"))
        #expect(try localCopies(folder).isEmpty)
        #expect(filesContaining("zmena-z-editoru", below: folder.url).isEmpty)
    }

    /// A plain note with no locked twin still gets the readable copy it always had.
    @Test(.timeLimit(.minutes(1)))
    func aPlainNoteWithAConflictStillGetsAReadableCopy() async throws {
        let folder = try lockNotesFolder()
        let session = try await unlockedSession(folder, lockFirst: false)
        defer { session.stop() }
        let (note, buffer) = try #require(await openForEditing(session, "Public.md"))
        buffer.type("zmena-z-editoru\n", in: note)
        try folder.replaceByRename("Public.md", "# Public\n\nprepsano jinym programem\n")

        note.saveNow()
        #expect(await eventually { note.conflict != nil })
        #expect(note.close())
        #expect(try localCopies(folder) == ["Public (local copy).md"])
    }

    // MARK: - A locked note that was unlocked or replaced elsewhere

    /// Another device unlocked the note for good: `Secret.md.n62lock` is gone and `Secret.md` is there. The user sees
    /// a conflict with that note, and the typed text survives the end of the session in an encrypted copy.
    @Test(.timeLimit(.minutes(1)))
    func aNoteUnlockedElsewhereIsAConflictAndTheTextSurvivesInAnEncryptedCopy() async throws {
        let folder = try lockNotesFolder()
        let session = try await unlockedSession(folder, lockFirst: true)
        let (note, buffer) = try await openLocked(session)
        buffer.type("zmena-z-editoru\n", in: note)
        try folder.remove("Secret.md.n62lock")
        try folder.write("Secret.md", "# Secret\n\nodemceno jinde\n")

        note.saveNow()
        #expect(await eventually { note.conflict != nil })
        #expect(note.conflict?.disk == "# Secret\n\nodemceno jinde\n")
        #expect(!folder.exists("Secret.md.n62lock"))
        let key = try #require(session.locks.currentSession)

        session.stop()
        #expect(try localCopies(folder) == ["Secret (local copy).md.n62lock"])
        let plain = try key.decrypt(try fileBytes(folder, "Secret (local copy).md.n62lock"))
        #expect(dataContains(plain, "zmena-z-editoru"))
        #expect(filesContaining("zmena-z-editoru", below: folder.url).isEmpty)
        #expect(try folder.readText("Secret.md") == "# Secret\n\nodemceno jinde\n")
    }

    /// The file cannot be read as the locked note it was: nothing can be offered, so saving is paused (it does not try
    /// again and again) and the text goes to an encrypted copy at the end.
    @Test(.timeLimit(.minutes(1)))
    func aLockedFileThatCannotBeReadPausesSavingAndTheTextSurvivesInAnEncryptedCopy() async throws {
        let folder = try lockNotesFolder()
        let session = try await unlockedSession(folder, lockFirst: true)
        let (note, buffer) = try await openLocked(session)
        buffer.type("zmena-z-editoru\n", in: note)
        try Data("not an encrypted note".utf8).write(to: folder.absolute("Secret.md.n62lock"))

        note.saveNow()
        #expect(await eventually { note.writeBlocked })
        guard case .failed = note.status else {
            Issue.record("the status must say that saving failed, got \(note.status)")
            return
        }
        #expect(note.isDirty)
        #expect(try fileBytes(folder, "Secret.md.n62lock") == Data("not an encrypted note".utf8))
        let key = try #require(session.locks.currentSession)

        session.stop()
        let plain = try key.decrypt(try fileBytes(folder, "Secret (local copy).md.n62lock"))
        #expect(dataContains(plain, "zmena-z-editoru"))
        #expect(filesContaining("zmena-z-editoru", below: folder.url).isEmpty)
    }

    // MARK: - The file the note remembers

    private final class Calls: @unchecked Sendable {
        private let lock = NSLock()
        private var count = 0
        func add() { lock.withLock { count += 1 } }
        var value: Int { lock.withLock { count } }
    }

    private func probe(_ calls: Calls) -> OpenNote.Access {
        OpenNote.Access(
            writer: { text, _ in
                calls.add()
                return NoteText.normalized(text)
            }, reader: { "" })
    }

    /// `present()` hands the note a new access (the file it just decrypted) only when what was read is a state of the
    /// file of its own; the echo of the note's own write keeps the file that write remembered.
    @Test(.timeLimit(.minutes(1)))
    func readingALockedNoteAgainTakesTheNewFileOnlyAfterARealChange() async throws {
        let folder = try lockNotesFolder()
        let session = try await unlockedSession(folder, lockFirst: true)
        defer { session.stop() }
        let (note, buffer) = try await openLocked(session)
        let calls = Calls()

        buffer.type("jedna\n", in: note)
        note.flushNow()
        // The echo of that write, read again: the access is not replaced.
        session.present(note.editor.text, at: "Secret.md.n62lock", access: probe(calls), readStartedAt: Date())
        buffer.type("dve\n", in: note)
        note.flushNow()
        #expect(calls.value == 0)
        #expect(!note.isDirty)

        // A read of a version that is not this editor's write: the new access is taken.
        session.present(
            "# Secret\n\nz jineho zarizeni\n", at: "Secret.md.n62lock", access: probe(calls), readStartedAt: Date())
        buffer.type("tri\n", in: note)
        note.flushNow()
        #expect(calls.value == 1)
    }

    /// Codex finding (PR 134): a reload of an unlocked note that began before the newest own save finished can return
    /// an older own save; it is no external change, so it raises no conflict and pauses no autosave.
    @Test(.timeLimit(.minutes(1)))
    func anOlderOwnSaveReadByAReloadOfALockedNoteIsNoConflict() async throws {
        let folder = try lockNotesFolder()
        let session = try await unlockedSession(folder, lockFirst: true)
        defer { session.stop() }
        let (note, buffer) = try await openLocked(session)
        let started = Date()
        buffer.type("jedna\n", in: note)
        note.flushNow()
        let older = note.editor.text
        buffer.type("dve\n", in: note)
        note.flushNow()
        buffer.type("tri", in: note)

        session.present(older, at: "Secret.md.n62lock", access: probe(Calls()), readStartedAt: started)
        #expect(note.conflict == nil)
        #expect(!note.writeBlocked)
    }
}

private final class DelayOnce: @unchecked Sendable {
    private let lock = NSLock()
    private var value = true
    func first() -> Bool {
        lock.withLock {
            defer { value = false }; return value
        }
    }
}

/// Blocks the calling thread (a test cannot call `wait` in an asynchronous context).
private func blockUntilSignaled(_ semaphore: DispatchSemaphore) { semaphore.wait() }
