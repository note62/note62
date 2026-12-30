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
        draft.writePlace("Harbour")
        try JournalStore(vault: session.vault).remove("Diary")
        await session.finishJournalDraft(draft)
        #expect(session.journalDraft(in: "Diary")?.text == "Kept" && draft.notice == .failed(.notFound("Diary")))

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
        #expect(draft.notice != nil)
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
}
#endif
