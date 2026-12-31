import EditorKit
import Foundation
import Testing
import VaultKit

@testable import SharedUI

/// An entry that the person emptied goes when it is left, before its journal closes (ADR 0015).
@MainActor
@Suite struct JournalLeavingTests {
    enum Leaving: CaseIterable, Sendable { case toAList, toAnotherNote, byLocking }

    private static let phone = PlatformAbilities(
        showsViews: true, previewsFiles: true, showsTabs: false, removesEmptiedEntries: true)

    private let entry = JournalFixture.entry

    /// Opens the note and deletes its text; returns what keeps the editor alive.
    private func empty(_ path: String, in session: VaultSession) async throws -> ViewLikeBuffer {
        let (note, buffer) = try #require(await openLikeTheApp(session, path))
        let all = NSRange(location: 0, length: note.text.utf16.count)
        buffer.applyUserEdit(TextEdit(range: all, replacement: "", selection: NSRange(location: 0, length: 0)))
        return buffer
    }

    private func leave(_ session: VaultSession, _ leaving: Leaving) async {
        switch leaving {
        case .toAList: session.noteIsOnScreen = false
        case .toAnotherNote: session.open("Public.md")
        case .byLocking: await session.leaveAndCloseJournal(containing: "Trip")
        }
    }

    /// The journal closes right after it is left, and nothing of a closed journal is read.
    @Test(arguments: Leaving.allCases)
    func anEmptiedEntryGoesBeforeItsJournalCloses(_ leaving: Leaving) async throws {
        let journal = try await JournalFixture(clock: TestClock(), lockAfter: 0)
        let session = journal.session
        defer { session.stop() }
        session.abilities = Self.phone
        session.openJournal(containing: entry)
        let buffer = try await empty(entry, in: session)
        await leave(session, leaving)
        #expect(await eventually { !journal.folder.exists(entry) && !session.canRead(entry) })
        #expect(session.openNotePath != entry)
        #expect(journal.folder.exists(JournalFixture.other))
        withExtendedLifetime(buffer) {}
    }

    @Test(arguments: Leaving.allCases)
    func anEntryWithTextStaysAndItsJournalCloses(_ leaving: Leaving) async throws {
        let journal = try await JournalFixture(clock: TestClock(), lockAfter: 0)
        let session = journal.session
        defer { session.stop() }
        session.abilities = Self.phone
        session.openJournal(containing: entry)
        await journal.show(entry)
        await leave(session, leaving)
        #expect(await eventually { !session.canRead(entry) })
        #expect(journal.folder.exists(entry))
    }

    /// On the iPad the page of a journal lies over the entry, which stays in the editor.
    @Test(arguments: ["Trip", "Diary"])
    func underThePageOfAJournalOnlyThatJournalStaysOpen(_ page: String) async throws {
        let journal = try await JournalFixture(clock: TestClock(), lockAfter: 0)
        let session = journal.session
        defer { session.stop() }
        session.abilities = Self.phone
        session.openJournal(containing: entry)
        await journal.show(entry)
        let showing = session.beginShowingFile(page)
        session.closeLeftJournals()
        #expect(session.canRead(entry), "the entry is still on screen")
        session.noteIsOnScreen = false
        #expect(await eventually { self.isDealtWith(session) })
        session.closeLeftJournals()
        #expect(session.canRead(entry) == (page == "Trip"))

        // Back from the page to the entry.
        session.noteIsOnScreen = true
        session.endShowingFile(showing)
        session.closeLeftJournals()
        #expect(session.canRead(entry) == (page == "Trip"))
    }

    /// Only the page still holds a journal: what left the editor is dealt with.
    private func isDealtWith(_ session: VaultSession) -> Bool {
        session.items.entriesBeingLeft.isEmpty && session.items.shownFiles.count == 1
    }

    enum LeavingATab: CaseIterable, Sendable {
        case toItsJournal, toAnotherTab, toAnotherNote, byClosingTheTab, byLocking
    }

    /// The Mac: the entry has a tab, and leaving it shows something in another one or in its place.
    @Test(arguments: LeavingATab.allCases)
    func withTabsAnEmptiedEntryGoesBeforeItsJournalCloses(_ leaving: LeavingATab) async throws {
        let journal = try await JournalFixture(clock: TestClock(), lockAfter: 0)
        let session = journal.session
        defer { session.stop() }
        #expect(session.abilities.showsTabs && session.abilities.removesEmptiedEntries)
        await journal.show("Public.md")
        let publicTab = try #require(session.activeTabID)
        session.keepTab(publicTab)
        session.openJournal(containing: entry)
        let buffer = try await empty(entry, in: session)
        let entryTab = try #require(session.activeTabID)
        #expect(entryTab != publicTab)
        switch leaving {
        case .toItsJournal: session.showJournal(atPath: "Trip")
        case .toAnotherTab: session.activateTab(publicTab)
        case .toAnotherNote: session.open("Secret.md.n62lock")
        case .byClosingTheTab: session.closeTab(entryTab)
        case .byLocking: await session.leaveAndCloseJournal(containing: "Trip")
        }
        #expect(await eventually { !journal.folder.exists(entry) })
        // The page of the journal keeps it open.
        if leaving != .toItsJournal { #expect(await eventually { !session.canRead(JournalFixture.other) }) }
        #expect(session.openNotePath != entry)
        #expect(session.tabShowing(entry) == nil, "no tab is left for it")
        #expect(journal.folder.exists(JournalFixture.other))
        withExtendedLifetime(buffer) {}
    }

    /// Lock is done when the entry, its tab and the content of the journal are gone, not a moment later (#1674).
    @Test func lockingWaitsForTheOpenEntry() async throws {
        // Which of the two removals of the entry is first changes from run to run.
        for _ in 0..<20 {
            let journal = try await JournalFixture(clock: TestClock(), lockAfter: 0)
            let session = journal.session
            defer { session.stop() }
            session.openJournal(containing: entry)
            let buffer = try await empty(entry, in: session)
            #expect(await session.leaveAndCloseJournal(containing: "Trip"))
            #expect(!journal.folder.exists(entry) && session.tabShowing(entry) == nil)
            #expect(session.items.entriesBeingLeft.isEmpty && !session.canRead(JournalFixture.other))
            withExtendedLifetime(buffer) {}
        }
    }

    /// The entry was left a moment before Lock: the journal must not close over it, or it would stay there empty.
    @Test(arguments: [0, 60], [false, true])
    func lockingWaitsForAnEntryLeftBefore(lockAfter: Int, fromAnotherWindow: Bool) async throws {
        let journal = try await JournalFixture(clock: TestClock(), lockAfter: lockAfter)
        let session = journal.session
        defer { session.stop() }
        let second = try await journal.secondWindow()
        defer { second.stop() }
        await journal.show("Public.md")
        let publicTab = try #require(session.activeTabID)
        session.keepTab(publicTab)
        session.openJournal(containing: entry)
        let buffer = try await empty(entry, in: session)
        session.activateTab(publicTab)
        #expect(!session.items.entriesBeingLeft.isEmpty)
        let locking = fromAnotherWindow ? second : session
        #expect(await locking.leaveAndCloseJournal(containing: "Trip"))
        #expect(!journal.folder.exists(entry) && session.tabShowing(entry) == nil)
        #expect(journal.folder.exists(JournalFixture.other) && !session.canRead(JournalFixture.other))
        withExtendedLifetime(buffer) {}
    }

    /// On the iPhone the note stays in the editor behind a list: only an entry without text is closed there.
    @Test func behindAListOnlyAnEmptiedEntryIsClosed() async throws {
        let folder = try TempFolder()
        let session = try await journalSession(folder)
        defer { session.stop() }
        session.abilities = Self.phone
        let path = "Diary/2026-12-29.md"
        try folder.write("Diary/Ideas.md", "Idea\n")
        await session.reload()

        #expect(await openLikeTheApp(session, path) != nil)
        await session.leaveAndWait()
        #expect(session.openNote?.path == path && folder.exists(path))

        let idea = try await empty("Diary/Ideas.md", in: session)
        await session.leaveAndWait()
        #expect(session.openNote?.path == "Diary/Ideas.md" && folder.exists("Diary/Ideas.md"), "no entry")

        // Without the ability nothing changes.
        session.abilities.removesEmptiedEntries = false
        let buffer = try await empty(path, in: session)
        await session.leaveAndWait()
        #expect(session.openNote?.path == path && folder.exists(path))

        session.abilities.removesEmptiedEntries = true
        session.noteIsOnScreen = false
        #expect(await eventually { !folder.exists(path) && session.openNote == nil })
        withExtendedLifetime((idea, buffer)) {}
    }

    @Test func anEntryThatAnotherWindowShowsStays() async throws {
        let folder = try TempFolder()
        let session = try await journalSession(folder)
        defer { session.stop() }
        let second = try await makeLockSession(folder, services: lockServices())
        defer { second.stop() }
        let path = "Diary/2026-12-29.md"
        for window in [session, second] { window.abilities = Self.phone }
        second.open(path)
        #expect(await eventually { second.openNote?.path == path })
        let buffer = try await empty(path, in: session)
        await session.leaveAndWait()
        #expect(session.openNote?.path == path && folder.exists(path))
        withExtendedLifetime(buffer) {}
    }
}

extension VaultSession {
    /// Leaves the note for a list and waits until everything that belongs to it is done; then it is on screen again.
    fileprivate func leaveAndWait() async {
        noteIsOnScreen = false
        #expect(await eventually { self.items.entriesBeingLeft.isEmpty })
        noteIsOnScreen = true
    }
}
