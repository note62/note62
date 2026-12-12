import Foundation
@_spi(Testing) import LockKit
import Testing
import VaultKit

@testable import SharedUI

@MainActor
@Suite struct LockedNotesAutoLockAndIndexTests {
    // MARK: - Automatic locking

    @Test func notesLockAfterTheIdleTimeout() async throws {
        let folder = try lockNotesFolder()
        let clock = TestClock()
        let session = try await makeLockSession(folder, services: lockServices(clock: clock, idle: 300))
        defer { session.stop() }
        _ = try await session.locks.setUp(password: "pw", withRecovery: false)
        try await session.lockNote("Secret.md")
        try await session.locks.unlock(password: "pw")  // locking the note locked the session
        session.open("Secret.md.n62lock")
        #expect(await eventually { session.openNote != nil })

        clock.advance(299)
        #expect(!session.locks.tick())
        #expect(session.locks.state == .unlocked)
        // Activity postpones it.
        session.locks.noteActivity()
        clock.advance(299)
        #expect(!session.locks.tick())
        clock.advance(2)
        #expect(session.locks.tick())
        #expect(session.locks.state == .locked)
        #expect(session.openNote == nil)
        #expect(session.note == .locked(path: "Secret.md.n62lock"))
    }

    @Test func aZeroTimeoutNeverLocks() async throws {
        let folder = try lockNotesFolder()
        let clock = TestClock()
        let session = try await makeLockSession(folder, services: lockServices(clock: clock, idle: 0))
        defer { session.stop() }
        _ = try await session.locks.setUp(password: "pw", withRecovery: false)
        clock.advance(100_000)
        #expect(!session.locks.tick())
        #expect(session.locks.state == .unlocked)
    }

    @Test func closingTheSessionLocks() async throws {
        let folder = try lockNotesFolder()
        let session = try await makeLockSession(folder, services: lockServices())
        _ = try await session.locks.setUp(password: "pw", withRecovery: false)
        session.stop()
        #expect(session.locks.state == .locked)
    }

    @Test func lockingIsPostponedWhenTheNoteCannotBeSaved() async throws {
        let folder = try lockNotesFolder()
        let session = try await makeLockSession(folder, services: lockServices())
        defer { session.stop() }
        _ = try await session.locks.setUp(password: "pw", withRecovery: false)
        try await session.lockNote("Secret.md")
        try await session.locks.unlock(password: "pw")  // locking the note locked the session
        session.open("Secret.md.n62lock")
        #expect(await eventually { session.openNote != nil })
        let note = try #require(session.openNote)
        let buffer = FakeBuffer()
        note.editor.attach(buffer)
        buffer.type("x", in: note)
        // The file is replaced by a folder: the write fails.
        try folder.remove("Secret.md.n62lock")
        try FileManager.default.createDirectory(
            at: folder.url.appendingPathComponent("Secret.md.n62lock"), withIntermediateDirectories: true)
        #expect(!session.lockNotes())
        #expect(session.locks.state == .unlocked)
        #expect(session.locks.lockBlocked)
        #expect(session.openNote != nil, "nothing typed is lost")
        withExtendedLifetime(buffer) {}
    }

    // MARK: - Index

    @Test func lockedNotesLeaveTheIndex() async throws {
        let folder = try lockNotesFolder()
        let indexFolder = folder.url.deletingLastPathComponent().appendingPathComponent("index-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: indexFolder) }
        let session = try await makeLockSession(
            folder, services: lockServices(), indexed: true, indexFolder: indexFolder)
        defer { session.stop() }
        let index = try #require(session.index)
        #expect(
            try await index.search(secret).map(\.note.path).sorted() == [
                "Private/Deep/Two.md", "Private/One.md", "Secret.md",
            ])
        _ = try await session.locks.setUp(password: "pw", withRecovery: false)

        _ = try await session.lockFolder("Private")
        try await session.lockNote("Secret.md")

        var hits = try await index.search(secret)
        for _ in 0..<200 where !hits.isEmpty {
            try await Task.sleep(for: .milliseconds(50))
            hits = try await index.search(secret)
        }
        #expect(hits.isEmpty, "the content of locked notes is not searchable")
        let notes = try await index.notes().map(\.path)
        #expect(!notes.contains { $0.hasSuffix(".n62lock") }, "a locked file is never indexed as a note")
        #expect(notes.contains("Public.md"))
        let titles = try await index.search("Secret")
        #expect(titles.isEmpty)
        // Not even as a remnant of a deleted row in the database files (SQLite keeps those unless told to wipe).
        var residue = filesContaining(secret, below: indexFolder)
        for _ in 0..<200 where !residue.isEmpty {  // the index scrubs its log right after the removal
            try await Task.sleep(for: .milliseconds(50))
            residue = filesContaining(secret, below: indexFolder)
        }
        #expect(residue.isEmpty)
    }

    @Test func aNoteLockedOutsideTheAppIsScrubbedAtTheFirstRun() async throws {
        let folder = try lockNotesFolder()
        let indexFolder = folder.url.deletingLastPathComponent().appendingPathComponent("index-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: indexFolder) }
        let first = try await makeLockSession(
            folder, services: lockServices(), indexed: true, indexFolder: indexFolder)
        #expect(try await first.index?.search(secret).count == 3)
        first.stop()
        // `n62 lock` (or another device) locked a note while the app was closed.
        try folder.remove("Secret.md")
        try folder.write("Secret.md.n62lock", "locked bytes")
        let second = try await makeLockSession(
            folder, services: lockServices(), indexed: true, indexFolder: indexFolder)
        defer { second.stop() }
        #expect(await eventually { second.scrubCount >= 1 })
        var residue = filesContaining("a heslo k wifi", below: indexFolder)
        for _ in 0..<200 where !residue.isEmpty {
            try await Task.sleep(for: .milliseconds(50))
            residue = filesContaining("a heslo k wifi", below: indexFolder)
        }
        #expect(residue.isEmpty)
    }

    @Test func removingAnOrdinaryNoteDoesNotScrubTheIndex() async throws {
        let folder = try TempFolder()
        try folder.write("A.md", "# A\n")
        try folder.write("B.md", "# B\n")
        let session = try await makeLockSession(folder, services: lockServices(), indexed: true)
        defer { session.stop() }
        try folder.remove("A.md")
        #expect(await eventually { session.root.item(at: "A.md") == nil })
        await session.waitForIndex()
        try await Task.sleep(for: .milliseconds(500))
        #expect(session.scrubCount == 0)
    }

    @Test func scrubRequestsAreMergedIntoOneRunningAndOneWaiting() async throws {
        let folder = try lockNotesFolder()
        let session = try await makeLockSession(folder, services: lockServices(), indexed: true)
        defer { session.stop() }
        for _ in 0..<20 { session.requestScrub() }
        #expect(await eventually { session.scrubCount >= 1 && !session.scrubRunning })
        #expect(session.scrubCount <= 2)
    }

    @Test func aNoteThatIsBeingLockedCannotBeOpened() async throws {
        let folder = try lockNotesFolder()
        let session = try await makeLockSession(folder, services: lockServices())
        defer { session.stop() }
        session.pathsBeingLocked = ["Public.md"]
        session.open("Public.md")
        session.select("Public.md")
        try await Task.sleep(for: .milliseconds(200))
        #expect(session.openNote == nil)
        #expect(session.note == .none)
    }

    @Test func aClosedNoteWithAFailedWriteIsWrittenBeforeItsFileIsLocked() async throws {
        let folder = try lockNotesFolder()
        let session = try await makeLockSession(folder, services: lockServices())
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
        // What was in the way is gone and the note is as it was when the editor read it.
        try folder.remove("Private")
        try folder.write("Private/One.md", "# One\n\n\(secret)\n")
        #expect(await eventually { session.root.item(at: "Private/One.md")?.kind == .note })
        try await session.lockNote("Private/One.md")
        #expect(session.unsavedClosedNotes.isEmpty)
        #expect(!folder.exists("Private/One.md"), "no plain file is left behind")
        #expect(folder.exists("Private/One.md.n62lock"))
        withExtendedLifetime(buffer) {}
    }

    @Test func anUnlockedNoteIsNotIndexedEither() async throws {
        let folder = try lockNotesFolder()
        let session = try await makeLockSession(folder, services: lockServices(), indexed: true)
        defer { session.stop() }
        _ = try await session.locks.setUp(password: "pw", withRecovery: false)
        try await session.lockNote("Secret.md")
        try await session.locks.unlock(password: "pw")  // locking the note locked the session
        session.open("Secret.md.n62lock")
        #expect(await eventually { session.openNote != nil })
        let note = try #require(session.openNote)
        let buffer = FakeBuffer()
        note.editor.attach(buffer)
        buffer.type("jedinecne-slovo-z-odemcene\n", in: note)
        note.saveNow()
        #expect(await eventually { note.status == .saved })
        try await Task.sleep(for: .seconds(1))
        let index = try #require(session.index)
        #expect(try await index.search("jedinecne-slovo-z-odemcene").isEmpty)
    }
}
