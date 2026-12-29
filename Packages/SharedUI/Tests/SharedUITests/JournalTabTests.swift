import Foundation
import Testing
import VaultKit

@testable import SharedUI

/// The page of a journal is what a tab shows (ADR 0015, docs/09).
@MainActor
@Suite struct JournalTabTests {
    private func folder() throws -> TempFolder {
        let folder = try TempFolder()
        let store = JournalStore(vault: try Vault.open(at: folder.url))
        for name in ["Diary", "Trips"] {
            try folder.write("\(name)/2026-12-29.md", "A day.\n")
            try store.save(JournalSettings(path: name))
        }
        try folder.write("Note.md", "A note.\n")
        return folder
    }

    private func session(_ folder: TempFolder, store: (any WorkspaceStore)? = nil) async throws -> VaultSession {
        let vault = try Vault.open(at: folder.url)
        let session = VaultSession(vault: vault, watcherBackend: .polling(interval: 0.1), workspaceStore: store)
        await session.start()
        return session
    }

    @Test func theNextJournalTakesTheTabAndBackReturns() async throws {
        let folder = try folder()
        let session = try await session(folder)
        defer { session.stop() }
        session.open("Note.md")
        session.showJournal(atPath: "Diary")
        #expect(session.shownJournalPath == "Diary")
        #expect(session.tabs.count == 2)
        #expect(session.openNote == nil)
        #expect(session.activeContent == .journal)

        session.showJournal(atPath: "Trips")
        #expect(session.shownJournalPath == "Trips")
        #expect(session.tabs.count == 2)
        #expect(session.canGoBack, "a journal is a folder, not a note")
        session.goBack()
        #expect(session.shownJournalPath == "Diary")
        session.goForward()
        #expect(session.shownJournalPath == "Trips")

        session.showTaskView(.today)
        #expect(session.shownJournalPath == nil)
        session.showJournal(atPath: "Trips")
        #expect(session.tabs.count == 3, "the tab that shows it is activated")
    }

    @Test func aHabitAndAJournalKeepTheirOwnTabs() async throws {
        let folder = try folder()
        try folder.write("Run.md", "---\nhabit: every day\n---\n")
        let session = try await session(folder)
        defer { session.stop() }
        session.showHabit(atPath: "Run.md")
        session.showJournal(atPath: "Diary")
        #expect(session.tabs.map(\.view) == [.habit("Run.md"), .journal("Diary")])
    }

    @Test func aRenameIsFollowedAndARestoredWindowShowsTheJournal() async throws {
        let folder = try folder()
        let store = MemoryWorkspaceStore()
        let first = try await session(folder, store: store)
        first.showJournal(atPath: "Diary")
        first.remapPaths([(from: "Diary/2026-12-29.md", to: "Log/2026-12-29.md"), (from: "Diary", to: "Log")])
        #expect(first.shownJournalPath == "Log")
        first.stop()

        try FileManager.default.moveItem(
            at: folder.url.appendingPathComponent("Diary"), to: folder.url.appendingPathComponent("Log"))
        let second = try await session(folder, store: store)
        #expect(second.shownJournalPath == "Log")
        second.stop()

        try FileManager.default.removeItem(at: folder.url.appendingPathComponent("Log"))
        let third = try await session(folder, store: store)
        defer { third.stop() }
        #expect(third.shownJournalPath == nil)
    }

    @Test func thePanelFollowsAJournalToItsSection() {
        #expect(ActiveContent.journal.area(current: .files) == .journals)
        #expect(ActiveContent.note.area(current: .journals) == .files)
    }
}
