import Foundation
import IconKit
import LockKit
import Testing
import VaultKit

@testable import SharedUI

/// The folder where new journals are created (#1547): the role in Folders and Roles, `Journals` by default.
@MainActor
@Suite struct NewJournalsFolderTests {
    private let plain = JournalSettings(path: "")

    @Test func withoutAChoiceItIsJournalsAndTheFirstJournalMakesIt() async throws {
        let folder = try TempFolder()
        try folder.write("Note.md")
        let session = try await makeIndexedSession(folder)
        defer { withExtendedLifetime(folder) { session.stop() } }
        #expect(!folder.exists("Journals"))
        #expect(try await session.createJournal(named: "Diary", settings: plain) == "Journals/Diary")
        #expect(await session.journalList().journals.map(\.path) == ["Journals/Diary"])
        #expect(session.folderIcon(atPath: "Journals") == .journal)
        #expect(try await session.createJournal(named: "Trip", settings: plain) == "Journals/Trip")
    }

    @Test func anExistingFolderOfThatNameIsUsedAndOldJournalsStay() async throws {
        let folder = try TempFolder()
        try folder.write("Journals/Ideas.md")
        let session = try await journalSession(folder)
        defer { withExtendedLifetime(folder) { session.stop() } }
        #expect(session.folderIcon(atPath: "Journals") == .journal)
        #expect(try await session.createJournal(named: "Trip", settings: plain) == "Journals/Trip")
        #expect(await session.journalList().journals.map(\.path) == ["Diary", "Other", "Journals/Trip"])
        #expect(folder.exists("Journals/Ideas.md"))
        #expect(session.archiveOffer(for: "Journals") == .unavailable(.hasRole))
    }

    @Test func theChosenFolderIsUsedAndMadeAgainWhenItIsMissing() async throws {
        let folder = try TempFolder()
        try folder.write("Life/Note.md")
        let session = try await makeIndexedSession(folder)
        defer { withExtendedLifetime(folder) { session.stop() } }
        let model = FolderRolesModel(vault: session.vault) { session.folderRolesDidChange() }
        #expect(model.choice(for: .newJournals) == .folder("Journals"))
        #expect(model.folders(for: .newJournals) == ["Journals", "Life"], "the default is offered before it exists")
        #expect(!model.canBeUnassigned(.newJournals))
        model.set(.folder("Life"), for: .newJournals)
        #expect(model.failure == nil && model.choice(for: .newJournals) == .folder("Life"))
        #expect(session.newJournalsFolder == "Life" && session.folderIcon(atPath: "Life") == .journal)
        #expect(try await session.createJournal(named: "Trip", settings: plain) == "Life/Trip")

        try folder.remove("Life")
        #expect(try await session.createJournal(named: "Trip", settings: plain) == "Life/Trip")
        #expect(!folder.exists("Journals"))
        model.set(.folder("Journals"), for: .newJournals)
        #expect(model.failure == nil && session.newJournalsFolder == "Journals")
    }

    @Test func aRenameAndAMoveInTheAppAreFollowed() async throws {
        let folder = try TempFolder()
        try folder.write("Life/Note.md")
        let session = try await makeIndexedSession(folder)
        defer { withExtendedLifetime(folder) { session.stop() } }
        try await session.createJournal(named: "Diary", settings: plain)
        let rename = try #require(session.renameModel(for: "Journals"))
        rename.name = "Books"
        await rename.submit()
        #expect(session.newJournalsFolder == "Books" && session.folderIcon(atPath: "Books") == .journal)
        _ = await session.moveItems(["Books"], into: "Life")
        #expect(try await session.createJournal(named: "Trip", settings: plain) == "Life/Books/Trip")
        #expect(await session.journalList().journals.map(\.path) == ["Life/Books/Diary", "Life/Books/Trip"])
    }

    @Test func aJournalAndWhatLiesInOneCannotHoldNewOnes() async throws {
        let folder = try TempFolder()
        try folder.write("Diary/2026/Note.md")
        try folder.write("Journals/2026-12-29.md")
        let store = JournalStore(vault: try Vault.open(at: folder.url))
        for path in ["Diary", "Journals"] { try store.save(JournalSettings(path: path)) }
        let session = try await makeIndexedSession(folder)
        defer { withExtendedLifetime(folder) { session.stop() } }
        // The default itself is a journal, from the time when new ones were made in the root.
        let new = JournalSettingsModel(session: session)
        #expect(new.problem(in: session) == .folderInJournal("Journals"), "the form says it before anything is made")
        new.name = "Trip"
        #expect(await new.submit() == nil)
        #expect(new.error == .folderInJournal("Journals"))
        #expect(!folder.exists("Journals/Trip") && !folder.exists("Trip"))

        let model = FolderRolesModel(vault: session.vault) { session.folderRolesDidChange() }
        #expect(model.folders(for: .newJournals) == ["Journals"], "what is set now, no other journal")
        for path in ["Diary", "Diary/2026"] {
            model.set(.folder(path), for: .newJournals)
            #expect(model.failure == String(localized: "That folder is a journal or lies in one."))
        }
        #expect(model.choice(for: .newJournals) == .folder("Journals"))
    }

    @Test func aMarkWithoutItsFolderIsNoObstacle() async throws {
        let folder = try TempFolder()
        let store = JournalStore(vault: try Vault.open(at: folder.url))
        try store.save(JournalSettings(path: "Journals", agents: true))
        let session = try await makeIndexedSession(folder)
        defer { withExtendedLifetime(folder) { session.stop() } }
        #expect(JournalSettingsModel(session: session).problem(in: session) == nil)
        try await session.createJournal(named: "Trip", settings: plain)
        #expect(store.marks().journals == [JournalSettings(path: "Journals/Trip")])
    }

    @Test func inAProtectedFolderTheNewJournalIsProtectedWithIt() async throws {
        let folder = try TempFolder()
        try folder.write("Journals/Ideas.md", "Text.\n")
        let session = try await journalSession(folder)
        defer { withExtendedLifetime(folder) { session.stop() } }
        _ = try await session.locks.setUp(password: "pw", withRecovery: false)
        _ = try await session.lockFolder("Journals")
        let model = JournalSettingsModel(session: session)
        #expect(model.isProtected(in: session) && model.isProtectedByFolder(in: session))
        model.name = "Trip"
        model.agents = true
        model.protects = true
        guard case .created("Journals/Trip", protect: false) = await model.submit() else {
            Issue.record("not created, or the protection would be asked for again")
            return
        }
        #expect(await session.journalList().journals.last == Journal(path: "Journals/Trip", isProtected: true))
        #expect(await session.journalSettings(of: "Journals/Trip")?.agents == false)
    }

    /// The user moves an older journal by hand.
    @Test func aJournalMovedIntoTheFolderKeepsItsSettingsProtectionAndPage() async throws {
        let folder = try TempFolder()
        let session = try await journalSession(folder)
        defer { withExtendedLifetime(folder) { session.stop() } }
        try await session.createJournal(named: "Trip", settings: plain)
        let settings = JournalSettings(path: "Diary", lockAfter: 300, suggestions: false, recordPlace: true)
        try await session.saveJournalSettings(settings)
        _ = try await session.locks.setUp(password: "pw", withRecovery: false)
        _ = try await session.lockFolder("Diary")
        try await session.locks.unlock(password: "pw")
        session.openJournal(containing: "Diary")
        session.showJournal(atPath: "Diary")

        _ = await session.moveItems(["Diary"], into: "Journals")
        var moved = settings
        moved.path = "Journals/Diary"
        #expect(await session.journalSettings(of: "Journals/Diary") == moved)
        #expect(await session.journalList().journals.first == Journal(path: "Journals/Diary", isProtected: true))
        #expect(session.shownJournalPath == "Journals/Diary")
        #expect(folder.exists("Journals/Diary/2026-12-29.md.n62lock"))
    }
}
