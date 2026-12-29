import Foundation
@_spi(Testing) import LockKit
import Testing
import VaultKit

@testable import SharedUI

/// A protected journal closes its own time after it was left: after no window shows it or one of its entries
/// (ADR 0015).
@MainActor
@Suite struct JournalTimingTests {
    private let entry = JournalFixture.entry

    @Test(arguments: [60, 300])
    func aJournalClosesItsTimeAfterItWasLeft(lockAfter: Int) async throws {
        let clock = TestClock()
        let journal = try await JournalFixture(clock: clock, lockAfter: lockAfter)
        let session = journal.session
        defer { session.stop() }
        session.openJournal(containing: entry)
        await journal.show(entry)
        clock.advance(1_000)
        session.locks.tick()
        #expect(session.canRead(entry))

        await journal.show(JournalFixture.outside)
        clock.advance(Double(lockAfter) - 1)
        session.locks.tick()
        #expect(session.canRead(entry))
        clock.advance(1)
        session.locks.tick()
        #expect(!session.canRead(entry) && session.canRead(JournalFixture.outside))
        #expect(session.openNote?.path == JournalFixture.outside)
    }

    @Test func comingBackInTimeStartsTheCountAgain() async throws {
        let clock = TestClock()
        let journal = try await JournalFixture(clock: clock, lockAfter: 60)
        let session = journal.session
        defer { session.stop() }
        session.openJournal(containing: entry)
        for _ in 0..<2 {
            await journal.show(entry)
            await journal.show(JournalFixture.outside)
            clock.advance(59)
            session.locks.tick()
            #expect(session.canRead(entry))
        }
        clock.advance(1)
        session.locks.tick()
        #expect(!session.canRead(entry))
    }

    /// No tick here: the journal closes by itself, and moving between its entries does not leave it.
    @Test func withoutADelayTheJournalClosesOnceItIsLeft() async throws {
        let journal = try await JournalFixture(clock: TestClock(), lockAfter: 0)
        let session = journal.session
        defer { session.stop() }
        session.open(entry)
        let panel = UnlockPanelModel(session: session, path: entry)
        panel.password = "pw"
        await panel.unlockWithPassword()
        #expect(await eventually { session.openNote?.path == entry })
        await journal.show(JournalFixture.other)
        #expect(session.canRead(entry))
        await journal.show("Public.md")
        #expect(await eventually { !session.canRead(entry) })
    }

    @Test func theCountStartsWhenTheLastWindowLeaves() async throws {
        let clock = TestClock()
        let journal = try await JournalFixture(clock: clock, lockAfter: 60)
        let first = journal.session
        defer { first.stop() }
        let second = try await journal.secondWindow()
        defer { second.stop() }
        first.openJournal(containing: entry)
        await journal.show(entry)
        await journal.show(JournalFixture.other, in: second)
        await journal.show(JournalFixture.outside)
        clock.advance(100)
        first.locks.tick()
        second.locks.tick()
        #expect(first.canRead(entry) && second.openNote?.path == JournalFixture.other)

        await journal.show("Public.md", in: second)
        clock.advance(59)
        first.locks.tick()
        #expect(second.canRead(entry))
        clock.advance(1)
        first.locks.tick()
        #expect(!first.canRead(entry) && !second.canRead(entry))
    }

    /// The text of an entry that was left with a failed write is still in memory: the journal waits for it, says so
    /// once and closes when the text is on the disk.
    @Test func aJournalWithUnsavedTextStaysOpenAndClosesAfterItIsSaved() async throws {
        let clock = TestClock()
        let journal = try await JournalFixture(clock: clock, lockAfter: 60)
        let session = journal.session
        defer { session.stop() }
        session.openJournal(containing: entry)
        await journal.show(entry)
        let buffer = FakeBuffer()
        let note = try #require(session.openNote)
        note.editor.attach(buffer)
        let url = journal.folder.url.appendingPathComponent(entry)
        let aside = journal.folder.url.appendingPathComponent("aside.bin")
        try FileManager.default.moveItem(at: url, to: aside)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        buffer.type("late-words", in: note)
        await journal.show(JournalFixture.outside)

        clock.advance(60)
        session.locks.tick()
        #expect(session.journalNotClosed && session.canRead(entry))
        session.journalNotClosed = false
        clock.advance(5)
        session.locks.tick()
        #expect(!session.journalNotClosed && session.canRead(entry))

        try FileManager.default.removeItem(at: url)
        try FileManager.default.moveItem(at: aside, to: url)
        clock.advance(5)
        session.locks.tick()
        #expect(!session.canRead(entry))
        let key = try #require(session.locks.currentSession)
        #expect(dataContains(try key.decrypt(try fileBytes(journal.folder, entry)), "late-words"))
        withExtendedLifetime(buffer) {}
    }

    /// The sheet of a protected attachment on the iPhone and iPad shows the journal without an entry in the editor.
    @Test func aShownAttachmentKeepsTheJournalOpen() async throws {
        let clock = TestClock()
        let journal = try await JournalFixture(clock: clock, lockAfter: 60)
        let session = journal.session
        defer { session.stop() }
        session.openJournal(containing: entry)
        let sheet = ShownProtectedAttachment(session: session, path: JournalFixture.picture)
        await sheet.load()
        clock.advance(100)
        session.locks.tick()
        #expect(sheet.content != .locked && session.canRead(entry))
        sheet.stop()
        clock.advance(60)
        session.locks.tick()
        #expect(!session.canRead(entry))
    }

    @Test func theShownPageOfTheJournalKeepsItOpen() async throws {
        let clock = TestClock()
        let journal = try await JournalFixture(clock: clock, lockAfter: 60)
        let session = journal.session
        defer { session.stop() }
        session.openJournal(containing: "Trip")
        let page = session.beginShowingFile("Trip")
        clock.advance(100)
        session.locks.tick()
        #expect(session.canRead(entry))
        session.endShowingFile(page)
        clock.advance(60)
        session.locks.tick()
        #expect(!session.canRead(entry))
    }

    /// The iPhone keeps the note of the editor when the person goes back to the list.
    @Test func aNoteThatIsNotOnScreenDoesNotKeepTheJournalOpen() async throws {
        let clock = TestClock()
        let journal = try await JournalFixture(clock: clock, lockAfter: 60)
        let session = journal.session
        defer { session.stop() }
        session.openJournal(containing: entry)
        await journal.show(entry)
        session.noteIsOnScreen = false
        clock.advance(60)
        session.locks.tick()
        #expect(await eventually { session.note == .locked(path: entry) && session.openNote == nil })
    }

    /// The Mac shows an image in place of the note and keeps the note: the entry under it is left. Going from the
    /// image to another note does not count as coming back.
    @Test(arguments: [false, true])
    func anEntryUnderAnImageFromElsewhereIsLeft(goingOn: Bool) async throws {
        let clock = TestClock()
        let journal = try await JournalFixture(clock: clock, lockAfter: 60)
        let session = journal.session
        defer { session.stop() }
        try journal.folder.writeBytes("outside.png", imageBytes("b"))
        await session.reload()
        session.openJournal(containing: entry)
        await journal.show(entry)
        session.select("outside.png")
        #expect(session.openAttachmentPath == "outside.png")
        clock.advance(59)
        session.locks.tick()
        #expect(session.canRead(entry))
        if goingOn { await journal.show("Public.md") }
        clock.advance(1)
        session.locks.tick()
        #expect(await eventually { !session.canRead(entry) })
    }

    @Test func closingTheImageOverAnEntryComesBackToIt() async throws {
        let clock = TestClock()
        let journal = try await JournalFixture(clock: clock, lockAfter: 60)
        let session = journal.session
        defer { session.stop() }
        try journal.folder.writeBytes("outside.png", imageBytes("b"))
        await session.reload()
        session.openJournal(containing: entry)
        await journal.show(entry)
        session.select("outside.png")
        clock.advance(59)
        session.closeAttachment()
        clock.advance(100)
        session.locks.tick()
        #expect(session.openNote?.path == entry && session.canRead(entry))
    }

    /// Opened, but nothing of it was ever shown.
    @Test func aJournalNobodyShowsClosesToo() async throws {
        let clock = TestClock()
        let journal = try await JournalFixture(clock: clock, lockAfter: 60)
        let session = journal.session
        defer { session.stop() }
        session.openJournal(containing: entry)
        clock.advance(60)
        session.locks.tick()
        #expect(!session.canRead(entry))
    }
}
