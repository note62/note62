import EditorKit
import Foundation
import Testing
import VaultKit

@testable import SharedUI

/// Another date of an entry, and the removal of one that was left empty (ADR 0015, J5).
@MainActor
@Suite struct JournalEntryChangesTests {
    private func entry(_ path: String) throws -> JournalEntry {
        JournalEntry(path: path, name: try #require(JournalEntryName(fileName: VaultPath.name(of: path))))
    }

    private func date(_ text: String) throws -> JournalDate { try #require(JournalDate(text)) }

    // MARK: - The date

    @Test func anotherDateRenamesTheEntryWithTheNextNumberOfTheDay() async throws {
        let folder = try TempFolder()
        let session = try await journalSession(folder)
        defer { session.stop() }
        try folder.write("Diary/2020-01-01.md", "First\n")
        try folder.write("Diary/Trip/2020-01-01 2.md", "Second\n")
        try folder.write("Diary/2026-12-29 Lake.md", "Lake\n")
        await session.reload()
        await session.waitForIndex()

        let day = try entry("Diary/2026-12-29.md")
        #expect(try await session.journalDateChange(of: day, in: "Diary", to: day.date) == nil)
        let change = try #require(
            try await session.journalDateChange(of: day, in: "Diary", to: try date("2020-01-01")))
        #expect(folder.exists("Diary/2026-12-29.md"), "nothing happens before the submit")
        await change.submit()
        #expect(folder.exists("Diary/2020-01-01 3.md") && !folder.exists("Diary/2026-12-29.md"))
        #expect(try session.vault.readNote(at: "Diary/2020-01-01.md") == "First\n")

        let titled = try entry("Diary/2026-12-29 Lake.md")
        try await #require(session.journalDateChange(of: titled, in: "Diary", to: try date("2020-01-01"))).submit()
        #expect(folder.exists("Diary/2020-01-01 Lake.md"))
        await #expect(throws: JournalError.notFound("Diary/2026-12-29.md")) {
            _ = try await session.journalDateChange(of: day, in: "Diary", to: try date("2021-01-01"))
        }
        // A rename would drop the question mark: the title is not changed behind the back of the user.
        try folder.write("Diary/2026-12-29 Why?.md")
        await session.reload()
        await #expect(throws: JournalError.invalidName) {
            _ = try await session.journalDateChange(
                of: try entry("Diary/2026-12-29 Why?.md"), in: "Diary", to: try date("2021-01-01"))
        }
        // Nor would it keep a title that ends like the extension.
        try folder.write("Diary/2026-12-29 Readme.md.md")
        await session.reload()
        await #expect(throws: JournalError.invalidName) {
            _ = try await session.journalDateChange(
                of: try entry("Diary/2026-12-29 Readme.md.md"), in: "Diary", to: try date("2021-01-01"))
        }
    }

    @Test func theLinksToTheEntryFollowItsDate() async throws {
        let folder = try TempFolder()
        try folder.write("Life/Links.md", "See [[Diary/2026-12-29]].\n")
        let session = try await journalSession(folder)
        defer { session.stop() }
        await session.waitForIndex()
        let change = try #require(
            try await session.journalDateChange(
                of: try entry("Diary/2026-12-29.md"), in: "Diary", to: try date("2025-05-05")))
        await change.submit()
        guard case .preview = change.phase else {
            Issue.record("another note changes, so it is shown first: \(change.phase)")
            return
        }
        await change.confirm()
        #expect(folder.exists("Diary/2025-05-05.md"))
        #expect(try session.vault.readNote(at: "Life/Links.md") == "See [[Diary/2025-05-05]].\n")
    }

    @Test func theDateOfAnEntryOfAClosedJournalIsNotChanged() async throws {
        let journal = try await JournalFixture(indexed: true)
        let session = journal.session
        defer { session.stop() }
        let entry = try entry(JournalFixture.entry)
        await #expect(throws: JournalError.locked) {
            _ = try await session.journalDateChange(of: entry, in: "Trip", to: try date("2025-05-05"))
        }
        session.openJournal(containing: JournalFixture.entry)
        let change = try #require(
            try await session.journalDateChange(of: entry, in: "Trip", to: try date("2025-05-05")))
        await change.submit()
        await change.confirm()
        #expect(journal.folder.exists("Trip/2025-05-05.md.n62lock") && !journal.folder.exists(entry.path))
        #expect(filesContaining(secret, below: journal.folder.url).isEmpty)
        #expect(session.canRead("Trip/2025-05-05.md.n62lock"))
    }

    // MARK: - An entry left empty

    @Test func onlyAnEntryWithoutContentIsRemoved() async throws {
        let folder = try TempFolder()
        let session = try await journalSession(folder)
        defer { session.stop() }
        let id = "id: 7E9F1C5A-3D8B-4C6E-9F21-5A7B8C9D0E1F"
        let empty = [
            "", " \n\n", "---\n\(id)\n---\n", "---\n\(id)\nplace: Lake\n---\n\n \n", "---\r\n\(id)\r\n---\r\n\r\n",
            "---\nplace: \"Pier #4\"\n\(id)\n---\n",
        ]
        let kept = [
            "x", "---\n\(id)\n---\n![](attachments/a.png)\n", "---\n\(id)\ntags: [a]\n---\n", "%% hidden %%\n",
            "---\n\(id)\n# mine\n---\n", "---\n[mine]: x\n---\n", "---\nplace: |\n  Long\n  text\n---\n",
            "---\nplace: {a: mine}\n---\n", "---\nid: [mine]\n---\n", "---\nplace: Lake # mine\n---\n",
            "---\n\(id)\n\n", "---\nid: [\n---\n", "---\nplace: \"Lake\nid: a memory I wrote\"\n---\n",
            "---\nplace: \"Lake\nplace: a memory I wrote\"\n---\n",
        ]
        let path = "Diary/2020-01-01.md"
        for text in empty {
            try folder.write(path, text)
            #expect(await session.removeEmptiedJournalEntry(at: path), "\(text.debugDescription)")
            #expect(!folder.exists(path) && session.root.item(at: path) == nil)
        }
        for text in kept {
            try folder.write(path, text)
            #expect(await !session.removeEmptiedJournalEntry(at: path), "\(text.debugDescription)")
            #expect(try fileBytes(folder, path) == Data(text.utf8))
        }
        // Empty notes that are no entries.
        for other in ["Life/2020-01-01.md", "Diary/Ideas.md", "Diary/attachments/2020-01-01.md"] {
            try folder.write(other, "")
            #expect(await !session.removeEmptiedJournalEntry(at: other))
            #expect(folder.exists(other))
        }
        #expect(await !session.removeEmptiedJournalEntry(at: "Diary/1999-01-01.md"))
        // While it is being protected, its encrypted file is about to take its place.
        try folder.write(path, "")
        session.pathsBeingLocked.insert(path)
        #expect(await !session.removeEmptiedJournalEntry(at: path) && folder.exists(path))
        session.pathsBeingLocked.remove(path)
        #expect(await session.removeEmptiedJournalEntry(at: path))
    }

    @Test func anEntryEmptiedInTheEditorIsRemovedAfterEveryWindowLeftIt() async throws {
        let folder = try TempFolder()
        let session = try await journalSession(folder)
        defer { session.stop() }
        let second = try await makeLockSession(folder, services: lockServices())
        defer { second.stop() }
        // Here it is removed by the call alone, not by itself when it is left.
        for window in [session, second] { window.abilities.removesEmptiedEntries = false }
        let path = "Diary/2026-12-29.md"
        second.open(path)
        #expect(await eventually { second.openNote?.path == path })
        let (note, buffer) = try #require(await openLikeTheApp(session, path))
        let all = NSRange(location: 0, length: note.text.utf16.count)
        buffer.applyUserEdit(TextEdit(range: all, replacement: "", selection: NSRange(location: 0, length: 0)))
        note.flushNow()
        #expect(!note.isDirty)
        #expect(await !session.removeEmptiedJournalEntry(at: path), "it is open here")
        session.open("Life/Note.md")
        #expect(await eventually { session.openNote?.path == "Life/Note.md" })
        #expect(await !session.removeEmptiedJournalEntry(at: path), "it is open in the other window")
        second.open("Life/Note.md")
        #expect(await eventually { second.openNote?.path == "Life/Note.md" })
        second.note = .loading(path: path)
        #expect(await !session.removeEmptiedJournalEntry(at: path), "the other window is reading it")
        second.open("Life/Note.md")
        #expect(await eventually { second.openNote?.path == "Life/Note.md" })
        #expect(await session.removeEmptiedJournalEntry(at: path))
        #expect(!folder.exists(path))
        withExtendedLifetime(buffer) {}
    }

    @Test func nothingOpensAnEntryThatIsBeingRemoved() async throws {
        let folder = try TempFolder()
        let session = try await journalSession(folder)
        defer { session.stop() }
        let second = try await makeLockSession(folder, services: lockServices())
        defer { second.stop() }
        let path = "Diary/2020-01-01.md"
        try folder.write(path, "")
        for window in [session, second] { await window.reload() }
        let removed = await session.removeEmptiedJournalEntry(at: path) {
            session.open(path)
            second.open(path)
            #expect(session.note.path != path && second.note.path != path)
        }
        #expect(removed && !folder.exists(path))
        // The name is free again.
        try folder.write(path, "New")
        for window in [session, second] { await window.reload() }
        second.open(path)
        #expect(await eventually { second.openNote?.path == path })
    }

    @Test func anEmptyEntryOfAClosedJournalIsNotReadAndStays() async throws {
        let journal = try await JournalFixture()
        let session = journal.session
        defer { session.stop() }
        let new = try await session.createJournalEntry(in: "Trip", on: try date("2020-01-01"), text: "")
        // A readable file that another app put into the closed journal is not looked at either.
        try journal.folder.write("Trip/2020-01-02.md", "")
        #expect(await !session.removeEmptiedJournalEntry(at: new.path))
        #expect(await !session.removeEmptiedJournalEntry(at: "Trip/2020-01-02.md"))
        #expect(journal.folder.exists(new.path) && journal.folder.exists("Trip/2020-01-02.md"))
        session.openJournal(containing: new.path)
        #expect(await session.removeEmptiedJournalEntry(at: new.path))
        #expect(!journal.folder.exists(new.path))
        #expect(await !session.removeEmptiedJournalEntry(at: JournalFixture.entry))
        #expect(journal.folder.exists(JournalFixture.entry))
    }
}
