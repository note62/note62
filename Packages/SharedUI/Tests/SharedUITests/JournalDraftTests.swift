#if canImport(AppKit)
import Foundation
import LockKit
import Testing
import VaultKit

@testable import SharedUI

/// The field of New Entry that the window keeps for the page of a journal (docs/09).
@MainActor
@Suite struct JournalDraftTests {
    private func session(_ folder: TempFolder) async throws -> VaultSession {
        try folder.write("Diary/2026-12-01.md", "Old\n")
        try JournalStore(vault: try Vault.open(at: folder.url)).save(JournalSettings(path: "Diary"))
        let session = VaultSession(
            vault: try Vault.open(at: folder.url), watcherBackend: .polling(interval: 0.1), workspaceStore: nil)
        await session.start()
        return session
    }

    private func entries(_ session: VaultSession, _ journal: String = "Diary") async throws -> [String] {
        try await session.journalEntries(of: journal).map(\.path)
    }

    @Test func leavingTheFieldWritesItsTextAndAnEmptyOneOnlyCloses() async throws {
        let folder = try TempFolder()
        let session = try await session(folder)
        defer { session.stop() }
        session.beginJournalEntry(in: "Diary")
        let empty = try #require(session.journalDraft(in: "Diary"))
        session.beginJournalEntry(in: "Diary")
        #expect(session.journalDraft(in: "Diary") === empty, "the open field is not replaced")
        await session.finishJournalDraft(empty)
        #expect(session.journalDraft(in: "Diary") == nil)
        #expect(try await entries(session).count == 1)

        session.beginJournalEntry(in: "Diary")
        let draft = try #require(session.journalDraft(in: "Diary"))
        draft.text = "A calm day"
        draft.date = try #require(JournalDate("2026-12-05"))
        #expect(session.notesAtRiskOnQuit() == ["Diary"], "the text is nowhere yet")
        #expect(session.hasUnsavedText())
        await session.finishJournalDraft(draft)
        #expect(session.journalDraft(in: "Diary") == nil && session.notesAtRiskOnQuit().isEmpty)
        #expect(try await entries(session).first == "Diary/2026-12-05.md")
    }

    @Test func cancelWritesNothing() async throws {
        let folder = try TempFolder()
        let session = try await session(folder)
        defer { session.stop() }
        session.beginJournalEntry(in: "Diary")
        let draft = try #require(session.journalDraft(in: "Diary"))
        draft.text = "Rather not"
        await session.discardJournalDraft(draft)
        #expect(session.journalDraft(in: "Diary") == nil)
        #expect(try await entries(session).count == 1)
    }

    @Test func aTextThatCannotBeWrittenStaysAndFollowsTheJournal() async throws {
        let folder = try TempFolder()
        let session = try await session(folder)
        defer { session.stop() }
        session.beginJournalEntry(in: "Diary")
        let draft = try #require(session.journalDraft(in: "Diary"))
        draft.text = "Kept"
        draft.place = "Harbour"
        try JournalStore(vault: session.vault).remove("Diary")
        await session.finishJournalDraft(draft)
        #expect(session.journalDraft(in: "Diary")?.text == "Kept" && draft.error == .notFound("Diary"))

        session.remapPaths([(from: "Diary", to: "Life")])
        #expect(session.journalDraft(in: "Diary") == nil)
        #expect(session.journalDraft(in: "Life")?.text == "Kept")
        #expect(session.journalDraft(in: "Life")?.place == "Harbour")
    }

    @Test func theTextIsStoredEncryptedWhenTheJournalClosed() async throws {
        let fixture = try await JournalFixture()
        let session = fixture.session
        defer { session.stop() }
        session.openJournal(containing: "Trip")
        session.beginJournalEntry(in: "Trip")
        let draft = try #require(session.journalDraft(in: "Trip"))
        draft.date = try #require(JournalDate("2027-01-02"))
        draft.text = "Private words"
        session.locks.lock()
        await session.finishJournalDraft(draft)
        #expect(session.journalDraft(in: "Trip") == nil)
        let stored = try Data(contentsOf: fixture.folder.url.appendingPathComponent("Trip/2027-01-02.md.n62lock"))
        #expect(stored.range(of: Data("Private words".utf8)) == nil)
    }

    /// Otherwise the panel that unlocks the journal would hide that something was not saved.
    @Test func aTextThatCannotBeWrittenStaysInFrontOfTheClosedJournal() async throws {
        let fixture = try await JournalFixture()
        let session = fixture.session
        defer { session.stop() }
        session.openJournal(containing: "Trip")
        session.beginJournalEntry(in: "Trip")
        let draft = try #require(session.journalDraft(in: "Trip"))
        draft.text = "Private words"
        #expect(session.shownJournalDraft(in: "Trip", isClosed: false) === draft)
        #expect(session.shownJournalDraft(in: "Trip", isClosed: true) == nil)
        try JournalStore(vault: session.vault).remove("Trip")
        await session.finishJournalDraft(draft)
        #expect(draft.error != nil)
        #expect(session.shownJournalDraft(in: "Trip", isClosed: true) === draft)
    }

    @Test func thePageCountsAsShowingItsJournal() async throws {
        let fixture = try await JournalFixture()
        defer { fixture.session.stop() }
        fixture.session.openJournal(containing: "Trip")
        #expect(!fixture.session.shows("Trip"))
        let showing = fixture.session.beginShowingFile("Trip")
        #expect(fixture.session.shows("Trip"))
        fixture.session.endShowingFile(showing)
        #expect(!fixture.session.shows("Trip"))
    }

    @Test func photosGoToTheEndOfTheEntryInTheEditor() async throws {
        let fixture = try await JournalFixture()
        let session = fixture.session
        defer { session.stop() }
        session.openJournal(containing: "Trip")
        let source = try TempFolder()
        try source.writeBytes("sea.png", imageBytes("s"))
        session.beginJournalEntry(in: "Trip")
        let draft = try #require(session.journalDraft(in: "Trip"))
        draft.date = try #require(JournalDate("2027-01-02"))
        draft.text = "By the sea"
        await session.addPhotos([source.url.appendingPathComponent("sea.png")], to: draft)
        #expect(session.journalDraft(in: "Trip") == nil)
        #expect(session.openNote?.path == "Trip/2027-01-02.md.n62lock")
        let text = try #require(session.openNote?.editor.text)
        let (words, link) = (try #require(text.range(of: "By the sea")), try #require(text.range(of: "![[sea")))
        #expect(words.upperBound < link.lowerBound)
        let files = try FileManager.default.contentsOfDirectory(
            atPath: fixture.folder.url.appendingPathComponent("Trip/attachments").path)
        #expect(
            files.contains { $0.hasPrefix("sea") }
                && files.allSatisfy { !$0.hasPrefix("sea") || $0.hasSuffix(".n62lock") })
    }

    @Test func anEntryMadeForAPhotoThatCannotBeStoredGoesAgain() async throws {
        let folder = try TempFolder()
        let session = try await session(folder)
        defer { session.stop() }
        session.beginJournalEntry(in: "Diary")
        let draft = try #require(session.journalDraft(in: "Diary"))
        await session.addPhotos([folder.url.appendingPathComponent("gone.png")], to: draft)
        #expect(try await entries(session).count == 1)
        #expect(session.shownJournalPath == "Diary")
    }

    @Test func anEntryMadeForAPhotoStaysWhileAnotherWindowShowsIt() async throws {
        let folder = try TempFolder()
        let session = try await session(folder)
        defer { session.stop() }
        let window = VaultSession(
            vault: try Vault.open(at: folder.url), watcherBackend: .polling(interval: 0.1), workspaceStore: nil)
        defer { window.stop() }
        await window.start()
        session.beginJournalEntry(in: "Diary")
        let draft = try #require(session.journalDraft(in: "Diary"))
        let path = try #require(await draft.makeForPicture())
        #expect(await eventually { window.root.item(at: path) != nil })
        window.open(path)
        #expect(await eventually { window.openNote?.path == path })
        await session.addPhotos([folder.url.appendingPathComponent("gone.png")], to: draft)
        #expect(folder.exists(path) && window.openNote?.path == path)
        #expect(await eventually { session.openNote?.path == path })
    }
}
#endif
