import Foundation
import LockKit
import SyncKit
import Testing
import VaultKit

@testable import SharedUI

/// The journals for the UI (ADR 0015, J5): the list, creating, settings, the rename and the trash with the mark.
@MainActor
@Suite struct JournalModelTests {
    private func marks(_ folder: TempFolder) throws -> [String] {
        JournalStore(vault: try Vault.open(at: folder.url)).marks().journals.map(\.path)
    }

    // MARK: - Listing

    @Test func aLongJournalIsListedByNamesWithoutReadingOrWritingAFile() async throws {
        let folder = try TempFolder()
        // Ten years of a daily journal, and what lies beside the entries.
        let start = Date(timeIntervalSince1970: 1_450_000_000)
        let utc = try #require(TimeZone(identifier: "UTC"))
        try await folder.writeMany(3650) {
            let day = JournalDate(start.addingTimeInterval(Double($0) * 86400), in: utc)!
            return "Diary/\(day)\($0 % 10 == 0 ? " 2" : "").md"
        }
        try folder.write("Diary/Trip/2026-12-29.md.n62lock", "not even a locked file")
        try folder.write("Diary/attachments/2026-12-29.md")
        try folder.write("Diary/Ideas.md")
        try folder.write("Diary/2026-13-01.md")
        try JournalStore(vault: try Vault.open(at: folder.url)).save(JournalSettings(path: "Diary"))
        let session = try await makeSession(folder)
        defer { session.stop() }
        // Nobody can read the entries: a listing that opens one fails.
        let entry = folder.url.appendingPathComponent("Diary/2020-01-02.md").path
        #expect(chmod(entry, 0) == 0)
        #expect(chmod(folder.url.appendingPathComponent("Diary/Trip/2026-12-29.md.n62lock").path, 0) == 0)
        let before = try everything(folder)

        let model = JournalsModel(session: session)
        await model.refresh()
        #expect(model.journals.map(\.path) == ["Diary"])
        #expect(model.entryCounts.isEmpty, "the entries are looked at only when a row asks")
        await model.loadEntryCount(of: try #require(model.journals.first))
        #expect(model.entryCounts == ["Diary": 3651])

        let entries = try await session.journalEntries(of: "Diary")
        #expect(entries.first?.path == "Diary/Trip/2026-12-29.md.n62lock")
        #expect(entries.contains { $0.path == "Diary/2020-01-02.md" })
        #expect(zip(entries, entries.dropFirst()).allSatisfy { $0.date >= $1.date })
        #expect(try everything(folder) == before, "nothing is cached on the disk")
    }

    /// Only the marks change: neither the tree of the vault nor the index says so.
    @Test func whileItIsShownTheListFollowsTheMarksOnTheDisk() async throws {
        let folder = try TempFolder()
        try folder.write("A/2026-12-29.md")
        try folder.write("B/2026-12-29.md")
        let session = try await makeSession(folder)
        defer { session.stop() }
        let store = JournalStore(vault: session.vault)
        try store.save(JournalSettings(path: "A"))
        let model = JournalsModel(session: session)
        let following = Task { await model.follow(interval: .milliseconds(20)) }
        #expect(await eventually { model.journals.map(\.path) == ["A"] })
        let revision = model.marksRevision
        try store.save(JournalSettings(path: "B"))
        #expect(await eventually { model.journals.map(\.path) == ["A", "B"] })
        // The list may have read the new mark one round before the marks were compared.
        #expect(
            await eventually { model.marksRevision > revision }, "the views read the numbers and the settings again")
        try store.remove("A")
        #expect(await eventually { model.journals.map(\.path) == ["B"] })
        // An empty journal in a folder: its mark stays and the index does not change.
        try FileManager.default.createDirectory(
            at: folder.url.appendingPathComponent("Life/Diary"), withIntermediateDirectories: true)
        try store.save(JournalSettings(path: "Life/Diary"))
        #expect(await eventually { model.journals.map(\.path).contains("Life/Diary") })
        try folder.remove("Life/Diary")
        #expect(await eventually { model.journals.map(\.path) == ["B"] })
        try folder.write(".note62/journals/broken.json", "{")
        #expect(await eventually { model.list?.isDamaged == true })
        following.cancel()
        await following.value
    }

    @Test func theListFollowsMarksAndFoldersAndSaysWhenAMarkIsDamaged() async throws {
        let folder = try TempFolder()
        try folder.write("B/2026-12-29.md")
        try folder.write("a/2026-12-29.md")
        let session = try await makeSession(folder)
        defer { session.stop() }
        let store = JournalStore(vault: session.vault)
        for path in ["B", "a", "Gone"] { try store.save(JournalSettings(path: path)) }
        let model = JournalsModel(session: session)
        await model.refresh()
        #expect(model.journals.map(\.path) == ["a", "B"], "a mark without a folder is no journal")
        #expect(model.list?.isDamaged == false)
        for journal in model.journals { await model.loadEntryCount(of: journal) }

        try folder.remove("B")
        try folder.write(".note62/journals/broken.json", "{")
        await model.refresh()
        #expect(model.journals.map(\.path) == ["a"])
        #expect(model.entryCounts == ["a": 1])
        #expect(model.list?.isDamaged == true)
        await #expect(throws: JournalError.notFound("B")) { try await session.journalEntries(of: "B") }
    }

    // MARK: - Creating and settings

    @Test func aNewJournalIsANewFolder() async throws {
        let folder = try TempFolder()
        try folder.write("Journals/Trip/Plan.md")
        try folder.write("Journals/Forms/Person.md")
        try folder.write("Journals/Days/2026-12-29.md")
        let session = try await makeSession(folder)
        defer { session.stop() }
        try session.setTemplatesFolder("Journals/Forms")
        try session.vault.setFolderRole(.journal, to: "Journals/Days")
        let model = JournalSettingsModel(session: session)
        #expect(!model.canSubmit)
        #expect(model.lockAfter == 60 && model.suggestions && !model.recordPlace && !model.agents)

        model.name = "Trip"
        #expect(await model.submit() == nil)
        #expect(model.error == .alreadyExists("Journals/Trip"), "an existing folder cannot become a journal")
        #expect(try marks(folder).isEmpty)
        for name in ["forms", "Days"] {
            model.name = name
            #expect(await model.submit() == nil)
            #expect(model.error == .reservedFolder("Journals/" + name))
        }
        model.name = "///"
        #expect(await model.submit() == nil)
        #expect(model.error == .invalidName)

        model.name = "Italy: 2026"
        model.lockAfter = 0
        model.agents = true
        model.protects = true
        guard case .created(let path, let protect) = await model.submit() else {
            Issue.record("not created")
            return
        }
        #expect(path == "Journals/Italy 2026" && protect && model.error == nil)
        #expect(session.root.item(at: path)?.isFolder == true)
        // Agents never get into a journal that is about to be protected.
        #expect(await session.journalSettings(of: path) == JournalSettings(path: path, lockAfter: 0, agents: false))
    }

    @Test func aFolderDeletedOutsideDoesNotBlockItsName() async throws {
        let folder = try TempFolder()
        let session = try await makeSession(folder)
        defer { session.stop() }
        try JournalStore(vault: session.vault).save(JournalSettings(path: "Journals/Trip", agents: true))
        try await session.createJournal(named: "Trip", settings: JournalSettings(path: ""))
        #expect(
            await session.journalSettings(of: "Journals/Trip") == JournalSettings(path: "Journals/Trip"))
    }

    @Test func settingsAreWrittenOnlyToAJournalThatIsThere() async throws {
        let folder = try TempFolder()
        try folder.write("Notes/A.md")
        let session = try await makeSession(folder)
        defer { session.stop() }
        let path = try await session.createJournal(named: "Diary", settings: JournalSettings(path: ""))
        let model = JournalSettingsModel(
            session: session, settings: try #require(await session.journalSettings(of: path)))
        model.lockAfter = 300
        model.recordPlace = true
        model.agents = true
        guard case .saved("Journals/Diary") = await model.submit() else {
            Issue.record("not saved")
            return
        }
        #expect(
            await session.journalSettings(of: path)
                == JournalSettings(path: path, lockAfter: 300, recordPlace: true, agents: true))
        // Neither a normal folder nor a journal that is gone becomes one.
        try folder.remove("Journals/Diary")
        for gone in ["Notes", "Journals/Diary"] {
            await #expect(throws: JournalError.notFound(gone)) {
                try await session.saveJournalSettings(JournalSettings(path: gone))
            }
        }
    }

    @Test func aProtectedJournalIsListedWhileLockedAndNeverOpensToAgents() async throws {
        let folder = try TempFolder()
        let session = try await journalSession(folder)
        defer { session.stop() }
        _ = try await session.locks.setUp(password: "pw", withRecovery: false)
        _ = try await session.lockFolder("Diary")
        #expect(session.locks.state == .locked)
        #expect(await session.journalList().journals.map(\.isProtected) == [true, false])
        #expect(try await session.journalEntries(of: "Diary").map(\.path) == ["Diary/2026-12-29.md.n62lock"])
        try await session.saveJournalSettings(JournalSettings(path: "Diary", agents: true))
        #expect(await session.journalSettings(of: "Diary")?.agents == false)

        // The mark and the protection follow a rename, and come back from the trash (a closed journal refuses both).
        try await session.locks.unlock(password: "pw")
        session.openJournal(containing: "Diary")
        let rename = try #require(session.renameModel(for: "Diary"))
        rename.name = "Private"
        await rename.submit()
        #expect(await session.journalList().journals.map(\.path) == ["Other", "Private"])
        #expect(await session.journalList().journals.map(\.isProtected) == [false, true])

        try await session.moveToTrash("Private")
        #expect(await session.journalList().journals.map(\.path) == ["Other"])
        try await session.restoreLastTrashed()
        #expect(await session.journalList().journals.map(\.isProtected) == [false, true])
    }

    // MARK: - The mark goes with the folder

    @Test func renameMoveAndTheirUndoTakeTheMarkAlong() async throws {
        let folder = try TempFolder()
        let session = try await journalSession(folder)
        defer { session.stop() }
        let model = JournalSettingsModel(
            session: session, settings: try #require(await session.journalSettings(of: "Diary")))
        model.name = "My life"
        guard case .saved("My life") = await model.submit() else {
            Issue.record("not renamed")
            return
        }
        #expect(folder.exists("My life/2026-12-29.md"))
        let expected = JournalSettings(path: "My life", lockAfter: 300, agents: true)
        #expect(await session.journalSettings(of: "My life") == expected)
        #expect(try marks(folder) == ["My life", "Other"])

        try await session.undoLastRefactor()
        #expect(try marks(folder) == ["Diary", "Other"])

        // With a folder above it.
        let move = try #require(session.moveModel(for: "Diary", into: "Life"))
        await move.submit()
        let above = try #require(session.renameModel(for: "Life"))
        above.name = "Years"
        await above.submit()
        #expect(try marks(folder) == ["Other", "Years/Diary"])
        #expect(session.unmarkedJournals.isEmpty)
    }

    @Test func aJournalIsNotMovedIntoAnotherOneNorOverAReservedFolder() async throws {
        let folder = try TempFolder()
        let session = try await journalSession(folder)
        defer { session.stop() }
        await #expect(throws: RefactorError.refactor(.invalidDestination("Other/Diary"))) {
            try await session.planRefactor(.move(path: "Diary", folder: "Other"))
        }
        await #expect(throws: RefactorError.refactor(.invalidDestination("Templates"))) {
            try await session.planRefactor(.rename(path: "Diary", name: "Templates"))
        }
        // Another case of the same name, and a normal folder in a journal, are fine.
        _ = try await session.planRefactor(.rename(path: "Diary", name: "diary"))
        _ = try await session.planRefactor(.move(path: "Life", folder: "Other"))
    }

    @Test func theTrashTakesTheMarkAndItsUndoGivesItBack() async throws {
        let folder = try TempFolder()
        let session = try await journalSession(folder)
        defer { session.stop() }
        try await session.moveToTrash("Diary")
        #expect(try marks(folder) == ["Other"])
        try await session.restoreLastTrashed()
        #expect(
            await session.journalSettings(of: "Diary")
                == JournalSettings(path: "Diary", lockAfter: 300, agents: true))

        // Something is at the place now: the folder stays in the trash and nothing there becomes a journal.
        try await session.moveToTrash("Diary")
        try folder.write("Diary/Plain.md")
        await #expect(throws: ItemError.restoreTargetExists("Diary")) { try await session.restoreLastTrashed() }
        #expect(try marks(folder) == ["Other"])

        // From the list of the trash the entry comes back into a journal beside it.
        let trash = VaultTrash(vault: session.vault)
        let item = try #require(try trash.items().first { $0.trashPath.contains("Diary") })
        #expect(try trash.restore(item) == "Diary (obnoveno)/2026-12-29.md")
        #expect(try marks(folder) == ["Diary (obnoveno)", "Other"])
    }

    @Test func aMarkLeftByADeletedFolderDoesNotTurnAnotherFolderIntoAJournal() async throws {
        let folder = try TempFolder()
        let session = try await journalSession(folder)
        defer { session.stop() }
        for path in ["Trip", "New"] { try JournalStore(vault: session.vault).save(JournalSettings(path: path)) }
        let rename = try #require(session.renameModel(for: "Life"))
        rename.name = "Trip"
        await rename.submit()
        #expect(folder.exists("Trip/Note.md"))
        #expect(try await session.makeFolder(named: "New") == "New")
        #expect(try marks(folder) == ["Diary", "Other"])
    }

    @Test(.enabled(if: geteuid() != 0, "root ignores the permissions"))
    func aMarkThatCannotFollowIsReported() async throws {
        let folder = try TempFolder()
        let session = try await journalSession(folder)
        defer { session.stop() }
        let marksFolder = folder.url.appendingPathComponent(".note62/journals").path
        #expect(chmod(marksFolder, 0o500) == 0)
        defer { chmod(marksFolder, 0o700) }
        let rename = try #require(session.renameModel(for: "Diary"))
        rename.name = "Life 2"
        await rename.submit()
        #expect(session.unmarkedJournals == ["Life 2"])

        session.unmarkedJournals = []
        chmod(marksFolder, 0o700)
        #expect(await session.moveItemsToTrash(["Other", "Life"]).failures.isEmpty)
        #expect(try marks(folder) == ["Diary"], "a selection takes the marks too")
        // A journal never comes back as an ordinary folder: it stays in the trash and its undo stays on offer.
        chmod(marksFolder, 0o500)
        await #expect(throws: ItemError.self) { try await session.restoreLastTrashed() }
        #expect(folder.exists("Life/Note.md") && !folder.exists("Other"))
        chmod(marksFolder, 0o700)
        try await session.restoreLastTrashed()
        #expect(try marks(folder) == ["Diary", "Other"])
    }
}

/// Every file and folder below the vault, hidden ones too.
func everything(_ folder: TempFolder) throws -> Set<String> {
    Set(try FileManager.default.subpathsOfDirectory(atPath: folder.url.path))
}

/// A vault with the journals `Diary` and `Other` and the normal folder `Life`.
@MainActor
func journalSession(_ folder: TempFolder, preferences: UserDefaults? = nil) async throws -> VaultSession {
    try folder.write("Diary/2026-12-29.md", "# Day\n")
    try folder.write("Other/2026-12-29.md", "# Day\n")
    try folder.write("Life/Note.md")
    let session = try await makeLockSession(
        folder, services: lockServices(), indexed: true, preferences: preferences)
    let store = JournalStore(vault: session.vault)
    try store.save(JournalSettings(path: "Diary", lockAfter: 300, agents: true))
    try store.save(JournalSettings(path: "Other"))
    return session
}
