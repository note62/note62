import Foundation
import LockKit
import Testing
import VaultKit

@testable import SharedUI

/// New entries of a journal (ADR 0015, J5).
@MainActor
@Suite struct NewJournalEntryTests {
    private let day = JournalDate(year: 2026, month: 12, day: 29)!

    @Test func anEntryIsMadeOnlyWithTextAndGetsTheNextNumberOfItsDay() async throws {
        let folder = try TempFolder()
        let session = try await journalSession(folder)
        defer { session.stop() }
        try folder.write("Diary/Trip/2026-12-29 2.md")
        let model = try #require(session.newJournalEntry(in: "Diary", on: day))
        let before = try everything(folder)
        #expect(await model.save() == nil)
        model.text = " \n"
        #expect(await model.save() == nil)
        #expect(try everything(folder) == before && model.error == nil)

        model.text = "A calm day."
        #expect(await model.save() == "Diary/2026-12-29 3.md", "entries in subfolders count")
        #expect(await model.save() == "Diary/2026-12-29 3.md", "made once")
        #expect(session.root.item(at: "Diary/2026-12-29 3.md") != nil)
        let text = try session.vault.readNote(at: "Diary/2026-12-29 3.md")
        #expect(withoutNewID(text) == "A calm day.\n")
        #expect(await model.discardIfEmpty() == false)

        // An earlier day, and today without asking.
        let memory = try #require(session.newJournalEntry(in: "Diary"))
        #expect(memory.date == JournalDate(session.now()))
        memory.date = try #require(JournalDate("1999-05-01"))
        memory.text = "Long ago"
        #expect(await memory.save() == "Diary/1999-05-01.md")

        let gone = try #require(session.newJournalEntry(in: "Life", on: day))
        gone.text = "x"
        #expect(await gone.save() == nil)
        #expect(gone.error == .notFound("Life") && gone.text == "x")
    }

    @Test func textWrittenAfterTheEntryWasMadeForAPictureIsNotLost() async throws {
        let folder = try TempFolder()
        let session = try await journalSession(folder)
        defer { session.stop() }
        let model = try #require(session.newJournalEntry(in: "Diary", on: day))
        let path = try #require(await model.makeForPicture())
        model.text = "After all"
        #expect(await model.discardIfEmpty() == false)
        #expect(await model.save() == path)
        #expect(withoutNewID(try session.vault.readNote(at: path)) == "After all\n")

        // The picture came first: the file is not replaced and the text stays in the field.
        let second = try #require(session.newJournalEntry(in: "Diary", on: day))
        let other = try #require(await second.makeForPicture())
        try folder.write(other, "![](attachments/a.png)\n")
        second.text = "Text"
        #expect(await second.save() == nil)
        #expect(second.error == .entryChanged && second.text == "Text")
        #expect(try session.vault.readNote(at: other) == "![](attachments/a.png)\n")
    }

    @Test func textTypedWhileTheEntryIsBeingWrittenIsWrittenToo() async throws {
        let folder = try TempFolder()
        let session = try await journalSession(folder)
        defer { session.stop() }
        let model = try #require(session.newJournalEntry(in: "Diary", on: day))
        model.text = "First"
        let saving = Task { await model.save() }
        while !model.isSaving { await Task.yield() }
        model.text = "First and second"
        let path = try #require(await saving.value)
        #expect(withoutNewID(try session.vault.readNote(at: path)) == "First and second\n")
        model.text = "Third"
        #expect(await model.save() == path)
        #expect(withoutNewID(try session.vault.readNote(at: path)) == "Third\n")
    }

    @Test func removingAnEmptyEntryNeverDeletesWhatSomebodyElseWritesIntoIt() async throws {
        let folder = try TempFolder()
        let vault = try Vault.open(at: folder.url)
        let (empty, path) = (Data("empty\n".utf8), "Diary/2026-12-29.md")
        for round in 0..<200 {
            try folder.write(path, "empty\n")
            let text = "written \(round)\n"
            let writer = Task.detached { try folder.replace(path, text) }
            _ = await OffMain.job { VaultSession.remove(path, ifItHolds: empty, in: vault) }.value
            try await writer.value
            #expect(!filesContaining(text, below: folder.url).isEmpty)
        }
    }

    @Test func twoWindowsNeverTakeTheSameNameNorRemoveWhatTheOtherOneWrites() async throws {
        let folder = try TempFolder()
        let session = try await journalSession(folder)
        defer { session.stop() }
        let window = try await makeLockSession(folder, services: lockServices(), autosave: .seconds(60))
        defer { window.stop() }
        let models = try (0..<12).map { index in
            let model = try #require((index % 2 == 0 ? session : window).newJournalEntry(in: "Diary", on: day))
            model.text = "Entry \(index)"
            return model
        }
        let tasks = models.map { model in Task { await model.save() } }
        var paths: Set<String> = []
        for task in tasks { paths.insert(try #require(await task.value)) }
        #expect(paths.count == 12)

        let empty = try #require(session.newJournalEntry(in: "Diary", on: day))
        let path = try #require(await empty.makeForPicture())
        #expect(await eventually { window.root.item(at: path) != nil })
        let (note, buffer) = try #require(await openLikeTheApp(window, path))
        buffer.text += "Unsaved"
        note.editor.userDidEdit()
        #expect(note.isDirty)
        #expect(await empty.discardIfEmpty() == false)
        #expect(folder.exists(path))
    }

    @Test func anEntryMadeForAPictureGoesWhenNothingCameIntoIt() async throws {
        let folder = try TempFolder()
        let session = try await journalSession(folder)
        defer { session.stop() }
        let left = try #require(session.newJournalEntry(in: "Diary", on: day))
        let path = try #require(await left.makeForPicture())
        #expect(folder.exists(path))
        #expect(await left.discardIfEmpty())
        #expect(!folder.exists(path) && session.root.item(at: path) == nil)

        let used = try #require(session.newJournalEntry(in: "Diary", on: day))
        let kept = try #require(await used.makeForPicture())
        try folder.write(kept, try session.vault.readNote(at: kept) + "![](attachments/a.png)\n")
        #expect(await used.discardIfEmpty() == false)
        #expect(folder.exists(kept))
    }

    @Test func nothingOpensAnUntouchedEntryThatIsBeingRemoved() async throws {
        let folder = try TempFolder()
        let session = try await journalSession(folder)
        defer { session.stop() }
        let window = try await makeLockSession(folder, services: lockServices())
        defer { window.stop() }
        let entry = try await session.createJournalEntry(in: "Diary", on: day, text: "")
        #expect(await eventually { window.root.item(at: entry.path) != nil })
        let removed = await session.removeUntouchedJournalEntry(entry) {
            session.open(entry.path)
            window.open(entry.path)
            #expect(session.note.path != entry.path && window.note.path != entry.path)
        }
        #expect(removed && !folder.exists(entry.path))

        // One that another window shows stays: what is typed there would have no file.
        let shown = try await session.createJournalEntry(in: "Diary", on: day, text: "")
        #expect(await eventually { window.root.item(at: shown.path) != nil })
        window.open(shown.path)
        #expect(await eventually { window.openNote?.path == shown.path })
        #expect(await session.removeUntouchedJournalEntry(shown) == false)
        #expect(folder.exists(shown.path))
    }

    @Test func aProtectedJournalTakesAnEntryWhileItIsLocked() async throws {
        let folder = try TempFolder()
        let session = try await journalSession(folder)
        defer { session.stop() }
        _ = try await session.locks.setUp(password: "pw", withRecovery: false)
        _ = try await session.lockFolder("Diary")
        #expect(session.locks.state == .locked)

        let model = try #require(session.newJournalEntry(in: "Diary", on: day))
        model.text = secret
        #expect(await model.save() == "Diary/2026-12-29 2.md.n62lock")
        let bytes = try fileBytes(folder, "Diary/2026-12-29 2.md.n62lock")
        #expect(bytes.starts(with: Data("N62LOCK 1".utf8)))
        #expect(filesContaining(secret, below: folder.url).isEmpty)
        let picture = try #require(session.newJournalEntry(in: "Diary", on: day))
        #expect(await picture.makeForPicture() == "Diary/2026-12-29 3.md.n62lock")
        picture.text = secret
        #expect(await picture.save() == "Diary/2026-12-29 3.md.n62lock")
        #expect(filesContaining(secret, below: folder.url).isEmpty)
        let left = try #require(session.newJournalEntry(in: "Diary", on: day))
        #expect(await left.makeForPicture() == "Diary/2026-12-29 4.md.n62lock")
        #expect(await left.discardIfEmpty())
        #expect(!folder.exists("Diary/2026-12-29 4.md.n62lock"))
        #expect(session.locks.state == .locked)

        // Without the keys nothing is written, least of all readable.
        try folder.remove(".note62/lock-keys")
        let before = try everything(folder)
        let failed = try #require(session.newJournalEntry(in: "Diary", on: day))
        failed.text = secret
        #expect(await failed.save() == nil)
        #expect(failed.error == .keysUnavailable)
        #expect(try everything(folder) == before)
    }
}

extension TempFolder {
    /// Replaces the file in one step, like a synchronization does.
    fileprivate func replace(_ path: String, _ text: String) throws {
        try Data(text.utf8).write(to: url.appendingPathComponent(path), options: .atomic)
    }
}
