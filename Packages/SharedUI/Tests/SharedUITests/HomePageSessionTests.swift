import Foundation
import Testing
import VaultKit

@testable import SharedUI

/// 2026-12-11 12:00 in the time zone of the test machine.
private let today: Date = {
    let parts = DateComponents(year: 2026, month: 12, day: 11, hour: 12, minute: 0)
    return NoteDates.calendar.date(from: parts) ?? Date()
}()

private func touch(_ folder: TempFolder, _ path: String, ageInSeconds: TimeInterval) throws {
    try FileManager.default.setAttributes(
        [.modificationDate: Date(timeIntervalSinceNow: -ageInSeconds)],
        ofItemAtPath: folder.url.appendingPathComponent(path).path)
}

/// Three notes, `Sub/B.md` is the newest.
private func notesFolder() throws -> TempFolder {
    let folder = try TempFolder()
    try folder.write("A.md", "# A\n")
    try folder.write("Sub/B.md", "# B\n")
    try folder.write("Home.md", "# Home\n")
    try touch(folder, "A.md", ageInSeconds: 300)
    try touch(folder, "Sub/B.md", ageInSeconds: 10)
    try touch(folder, "Home.md", ageInSeconds: 600)
    return folder
}

/// A window of the vault with the home page `page` stored before it opens (the notes of ``notesFolder()`` unless
/// a folder is given).
@MainActor
private func homeSession(
    _ page: HomePage, store: (any WorkspaceStore)? = nil, folder given: TempFolder? = nil
) async throws -> (session: VaultSession, folder: TempFolder) {
    let folder = try given ?? notesFolder()
    let vault = try Vault.open(at: folder.url)
    try vault.setHomePage(page)
    let session = VaultSession(
        vault: vault, watcherBackend: .polling(interval: 0.1), autosaveDelay: .milliseconds(60),
        workspaceStore: store)
    session.now = { today }
    await session.start()
    return (session, folder)
}

@MainActor
@Suite struct HomePageSessionTests {
    @Test func theHomeNoteIsOpenedWhenTheVaultIsOpened() async throws {
        let (session, folder) = try await homeSession(.note("Home.md"))
        defer {
            session.stop()
            withExtendedLifetime(folder) {}
        }
        await session.homeStartTask?.value
        #expect(session.tabs.map(\.path) == ["Home.md"])
        #expect(session.activeTab?.path == "Home.md")
    }

    @Test func withoutAHomePageNothingIsOpened() async throws {
        let (session, folder) = try await homeSession(.none)
        defer {
            session.stop()
            withExtendedLifetime(folder) {}
        }
        #expect(session.homeStartTask == nil)
        #expect(session.tabs.isEmpty)
    }

    @Test func restoredTabsStayAndTheHomeNoteBecomesTheActiveOne() async throws {
        let store = MemoryWorkspaceStore()
        let folder = try TempFolder()
        try folder.write("A.md", "# A\n")
        try folder.write("Home.md", "# Home\n")
        let vault = try Vault.open(at: folder.url)
        var history = NavigationHistory()
        history.visit("A.md")
        let tab = NoteTab(history: history)
        store.save(SavedWorkspace(tabs: [tab], activeTab: tab.id, expanded: []), vault: vault.id)
        let (session, _) = try await homeSession(.note("Home.md"), store: store, folder: folder)
        defer {
            session.stop()
            withExtendedLifetime(folder) {}
        }
        await session.homeStartTask?.value
        #expect(session.tabs.map(\.path) == ["A.md", "Home.md"])
        #expect(session.activeTab?.path == "Home.md")
    }

    @Test func aTabWithTheHomeNoteIsOnlyActivated() async throws {
        let store = MemoryWorkspaceStore()
        let folder = try TempFolder()
        try folder.write("A.md", "# A\n")
        try folder.write("Home.md", "# Home\n")
        let vault = try Vault.open(at: folder.url)
        var home = NavigationHistory()
        home.visit("Home.md")
        var other = NavigationHistory()
        other.visit("A.md")
        let tabs = [NoteTab(history: home), NoteTab(history: other)]
        store.save(SavedWorkspace(tabs: tabs, activeTab: tabs[1].id, expanded: []), vault: vault.id)
        let (session, _) = try await homeSession(.note("Home.md"), store: store, folder: folder)
        defer {
            session.stop()
            withExtendedLifetime(folder) {}
        }
        await session.homeStartTask?.value
        #expect(session.tabs.map(\.path) == ["Home.md", "A.md"])
        #expect(session.activeTab?.path == "Home.md")
    }

    @Test func aMissingHomeNoteActsAsNone() async throws {
        let (session, folder) = try await homeSession(.note("Gone.md"))
        defer {
            session.stop()
            withExtendedLifetime(folder) {}
        }
        await session.homeStartTask?.value
        #expect(session.tabs.isEmpty)
        #expect(session.homePageIsMissing)
        #expect(session.homePage == .note("Gone.md"))
        // The last tab closes: the note changed last takes its place, as without a home page.
        session.open("A.md")
        session.closeActiveTab()
        await session.emptyWindowTask?.value
        #expect(session.tabs.map(\.path) == ["Sub/B.md"])
    }

    @Test func theDailyNoteIsOpenedAndCreatedWhenTheVaultIsOpened() async throws {
        let (session, folder) = try await homeSession(.dailyNote)
        defer {
            session.stop()
            withExtendedLifetime(folder) {}
        }
        await session.homeStartTask?.value
        #expect(session.tabs.map(\.path) == ["Journal/2026-12-11.md"])
        #expect(folder.exists("Journal/2026-12-11.md"))
    }

    /// A link opened right after the start (`note62://open` of a closed vault) is not replaced by the home page.
    @Test func theDailyHomePageIsOpenWhenTheStartEnds() async throws {
        let (session, folder) = try await homeSession(.dailyNote)
        defer {
            session.stop()
            withExtendedLifetime(folder) {}
        }
        #expect(session.tabs.map(\.path) == ["Journal/2026-12-11.md"])
        session.open("A.md")
        await session.homeStartTask?.value
        #expect(session.activeTab?.path == "A.md")
    }

    /// The home note being moved to the trash cannot be opened: the last tab closing takes the note changed last.
    @Test func aHomeNoteBeingTrashedIsNotTheReplacement() async throws {
        let (session, folder) = try await homeSession(.note("Home.md"))
        defer {
            session.stop()
            withExtendedLifetime(folder) {}
        }
        session.items.beingTrashed.insert("Home.md")
        #expect(await session.emptyWindowTarget() == .note("Sub/B.md"))
        session.items.beingTrashed.remove("Home.md")
        #expect(await session.emptyWindowTarget() == .note("Home.md"))
    }

    /// Today's daily note being moved to the trash from the last tab: the note changed last takes its place.
    @Test func aDailyHomeNoteBeingTrashedIsNotTheReplacement() async throws {
        let (session, folder) = try await homeSession(.dailyNote)
        defer {
            session.stop()
            withExtendedLifetime(folder) {}
        }
        session.items.beingTrashed.insert("Journal/2026-12-11.md")
        session.closeActiveTab()
        await session.emptyWindowTask?.value
        #expect(session.tabs.map(\.path) == ["Sub/B.md"])
    }

    @Test func closingTheLastTabOpensTheHomeNote() async throws {
        let (session, folder) = try await homeSession(.note("Home.md"))
        defer {
            session.stop()
            withExtendedLifetime(folder) {}
        }
        await session.homeStartTask?.value
        session.open("A.md")
        session.closeActiveTab()
        await session.emptyWindowTask?.value
        #expect(session.tabs.map(\.path) == ["Home.md"])
    }

    @Test func closingTheLastTabOpensTheDailyNote() async throws {
        let (session, folder) = try await homeSession(.dailyNote)
        defer {
            session.stop()
            withExtendedLifetime(folder) {}
        }
        await session.homeStartTask?.value
        session.open("A.md")
        session.closeActiveTab()
        await session.emptyWindowTask?.value
        #expect(session.tabs.map(\.path) == ["Journal/2026-12-11.md"])
        #expect(folder.exists("Journal/2026-12-11.md"))
    }

    @Test func theDailyHomePageNeedsTheDailyNotes() async throws {
        let folder = try notesFolder()
        try Vault.open(at: folder.url).setFolderRole(.journal, unused: true)
        let (session, _) = try await homeSession(.dailyNote, folder: folder)
        defer { session.stop() }
        await session.homeStartTask?.value
        #expect(session.tabs.isEmpty)
        session.open("A.md")
        session.closeActiveTab()
        await session.emptyWindowTask?.value
        #expect(session.tabs.map(\.path) == ["Sub/B.md"])
        #expect(!folder.exists("Journal"))
    }

    @Test func thePhoneOpensNoHomePageOnItsOwn() async throws {
        let folder = try TempFolder()
        try folder.write("Home.md", "# Home\n")
        let vault = try Vault.open(at: folder.url)
        try vault.setHomePage(.note("Home.md"))
        let session = VaultSession(vault: vault, watcherBackend: .polling(interval: 0.1))
        session.fillsEmptyWindow = false
        await session.start()
        defer {
            session.stop()
            withExtendedLifetime(folder) {}
        }
        #expect(session.homeStartTask == nil)
        #expect(session.tabs.isEmpty)
    }

    @Test func theHomeNoteFollowsARenameAndAMove() async throws {
        let folder = try notesFolder()
        try Vault.open(at: folder.url).setHomePage(.note("Home.md"))
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        #expect(session.homePage == .note("Home.md"))
        let rename = try #require(session.renameModel(for: "Home.md"))
        rename.name = "Start"
        await rename.submit()
        if case .preview = rename.phase { await rename.confirm() }
        #expect(session.homePage == .note("Start.md"))
        #expect(session.vault.loadHomePage() == .note("Start.md"))
        let move = try #require(session.moveModel(for: "Start.md", into: "Sub"))
        await move.submit()
        if case .preview = move.phase { await move.confirm() }
        #expect(session.homePage == .note("Sub/Start.md"))
        #expect(!session.homePageIsMissing)
    }

    @Test func settingTheHomePageIsWrittenToTheVault() async throws {
        let (session, folder) = try await homeSession(.none)
        defer {
            session.stop()
            withExtendedLifetime(folder) {}
        }
        #expect(session.setHomePage(.note("A.md")))
        #expect(session.homePage == .note("A.md"))
        #expect(session.vault.loadHomePage() == .note("A.md"))
    }
}
