import Foundation
import Testing
import VaultKit

@testable import SharedUI

/// 2026-12-11 12:00 in the time zone of the test machine.
private let today: Date = {
    let parts = DateComponents(year: 2026, month: 12, day: 11, hour: 12, minute: 0)
    return NoteDates.calendar.date(from: parts) ?? Date()
}()

/// A vault with `A.md`, `Sub/B.md` and `Home.md` whose stored workspace has a tab of `A.md`, the folder `Sub`
/// expanded and `A.md` pinned. No window is opened.
@MainActor
private struct Fixture {
    let folder: TempFolder
    let store = MemoryWorkspaceStore()
    let preferences = TestDefaults("startup")
    let vaultID: UUID

    init(_ page: HomePage) throws {
        folder = try TempFolder()
        try folder.write("A.md", "# A\n")
        try folder.write("Sub/B.md", "# B\n")
        try folder.write("Home.md", "# Home\n")
        let vault = try Vault.open(at: folder.url)
        try vault.setHomePage(page)
        vaultID = vault.id
        var history = NavigationHistory()
        history.visit("A.md")
        let tab = NoteTab(history: history)
        store.save(
            SavedWorkspace(tabs: [tab], activeTab: tab.id, expanded: ["Sub"], pinned: ["A.md"]), vault: vault.id)
    }

    var stored: String? { preferences.defaults.string(forKey: StartupBehavior.storageKey) }

    func choose(_ choice: StartupBehavior) {
        preferences.defaults.set(choice.rawValue, forKey: StartupBehavior.storageKey)
    }

    /// Starts a session as `mode` says (a window start that may still move a stored "reopen" by default).
    func start(_ mode: VaultStart? = nil, movesReopen: Bool = false) async throws -> VaultSession {
        let vault = try Vault.open(at: folder.url)
        let session = VaultSession(
            vault: vault, watcherBackend: .polling(interval: 0.1), autosaveDelay: .milliseconds(60),
            workspaceStore: store)
        session.now = { today }
        session.managesTabs = true
        session.startMode = mode ?? .window(preferences.defaults, movesReopen: movesReopen)
        await session.start()
        await session.homeStartTask?.value
        return session
    }
}

@MainActor
@Suite struct StartupHomePageTests {
    @Test func reopeningRestoresTheTabsWithoutTheHomePage() async throws {
        let fixture = try Fixture(.note("Home.md"))
        fixture.choose(.restore)
        let session = try await fixture.start()
        defer { session.stop() }
        #expect(session.tabs.map(\.path) == ["A.md"])
        #expect(session.activeTab?.path == "A.md")
        #expect(fixture.stored == StartupBehavior.restore.rawValue)
    }

    @Test func theHomePageChoiceShowsOnlyTheHomePage() async throws {
        let fixture = try Fixture(.note("Home.md"))
        fixture.choose(.homePage)
        let session = try await fixture.start()
        defer { session.stop() }
        #expect(session.tabs.map(\.path) == ["Home.md"])
        #expect(session.activeTab?.path == "Home.md")
        #expect(session.expanded.contains("Sub"))
        #expect(session.pinnedNotes == ["A.md"])
        // The stored tabs are what is open now.
        #expect(fixture.store.saved[fixture.vaultID]?.tabs.map(\.path) == ["Home.md"])
    }

    @Test func theDailyNoteIsCreatedForTheHomePageChoice() async throws {
        let fixture = try Fixture(.dailyNote)
        fixture.choose(.homePage)
        let session = try await fixture.start()
        defer { session.stop() }
        #expect(session.tabs.map(\.path) == ["Journal/2026-12-11.md"])
    }

    @Test(arguments: [HomePage.none, .note("Gone.md"), .note("Secret.md.n62lock")])
    func withoutAUsableHomePageTheTabsAreRestored(page: HomePage) async throws {
        let fixture = try Fixture(page)
        try fixture.folder.write("Secret.md.n62lock", "locked bytes")
        fixture.choose(.homePage)
        let session = try await fixture.start()
        defer { session.stop() }
        #expect(session.tabs.map(\.path) == ["A.md"])
        #expect(fixture.stored == StartupBehavior.homePage.rawValue)
    }

    @Test func withoutDailyNotesTheTabsAreRestored() async throws {
        let fixture = try Fixture(.dailyNote)
        try Vault.open(at: fixture.folder.url).setFolderRole(.journal, unused: true)
        fixture.choose(.homePage)
        let session = try await fixture.start()
        defer { session.stop() }
        #expect(session.tabs.map(\.path) == ["A.md"])
        #expect(!fixture.folder.exists("Journal"))
    }

    @Test func noStoredChoiceWithAHomePageBecomesTheHomePageChoice() async throws {
        let fixture = try Fixture(.note("Home.md"))
        let session = try await fixture.start()
        defer { session.stop() }
        #expect(session.tabs.map(\.path) == ["Home.md"])
        #expect(fixture.stored == StartupBehavior.homePage.rawValue)
    }

    @Test func noStoredChoiceWithoutAHomePageStaysUnset() async throws {
        let fixture = try Fixture(.none)
        let session = try await fixture.start(movesReopen: true)
        defer { session.stop() }
        #expect(session.tabs.map(\.path) == ["A.md"])
        #expect(fixture.stored == nil)
    }

    @Test func aStoredReopenIsMovedOnlyOnce() async throws {
        let fixture = try Fixture(.note("Home.md"))
        fixture.choose(.restore)
        #expect(StartupBehavior.claimHomePageMigration(fixture.preferences.defaults))
        let first = try await fixture.start(movesReopen: true)
        #expect(first.tabs.map(\.path) == ["Home.md"])
        #expect(fixture.stored == StartupBehavior.homePage.rawValue)
        first.stop()

        // A later choice of "reopen" is respected.
        fixture.choose(.restore)
        #expect(!StartupBehavior.claimHomePageMigration(fixture.preferences.defaults))
        let second = try await fixture.start(movesReopen: false)
        defer { second.stop() }
        #expect(fixture.stored == StartupBehavior.restore.rawValue)
        #expect(second.tabs.map(\.path) == ["Home.md"])  // the tabs as they were left
    }

    @Test func openingByHandRestoresTheTabsAndOpensTheHomePage() async throws {
        let fixture = try Fixture(.note("Home.md"))
        fixture.choose(.homePage)
        let session = try await fixture.start(.byHand)
        defer { session.stop() }
        #expect(session.tabs.map(\.path) == ["A.md", "Home.md"])
        #expect(session.activeTab?.path == "Home.md")
    }

    @Test func theDeskOfTheMenuBarLeavesTheTabsAlone() async throws {
        let fixture = try Fixture(.note("Home.md"))
        let session = try await fixture.start(.restoreTabs)
        defer { session.stop() }
        #expect(session.tabs.map(\.path) == ["A.md"])
        #expect(fixture.stored == nil)
    }

    @Test func aWindowStartOpensTheLastVaultUnlessTheWindowIsToBeEmpty() async throws {
        let fixture = try Fixture(.note("Home.md"))
        let bookmarks = FakeBookmarks()
        let vaults = InMemoryVaultStore()
        let first = AppModel(
            store: vaults, bookmarks: bookmarks.service, welcomeNote: { WelcomeNote(fileName: "w.md", text: "w") },
            watcherBackend: .polling(interval: 0.1))
        await first.open(folder: fixture.folder.url)
        first.shutdown()

        let window = AppModel(
            store: vaults, bookmarks: bookmarks.service, welcomeNote: { WelcomeNote(fileName: "w.md", text: "w") },
            watcherBackend: .polling(interval: 0.1))
        defer { window.shutdown() }
        fixture.choose(.empty)
        await window.startWindow(defaults: fixture.preferences.defaults)
        #expect(window.session == nil)
        #expect(fixture.preferences.defaults.bool(forKey: StartupBehavior.homePageMigratedKey))

        fixture.choose(.restore)
        await window.startWindow(defaults: fixture.preferences.defaults)
        #expect(window.session != nil)
        // The first start was already used: the choice stays.
        #expect(fixture.stored == StartupBehavior.restore.rawValue)
    }

    @Test func theMenuOffersTheHomePageChoiceWhereItMakesSense() {
        let all = StartupBehavior.allCases
        let without: [StartupBehavior] = [.restore, .empty]
        #expect(StartupBehavior.choices(openVaultHomePage: nil, current: .restore) == all)
        #expect(StartupBehavior.choices(openVaultHomePage: .note("Home.md"), current: .restore) == all)
        #expect(StartupBehavior.choices(openVaultHomePage: .dailyNote, current: .empty) == all)
        #expect(StartupBehavior.choices(openVaultHomePage: HomePage.none, current: .restore) == without)
        #expect(StartupBehavior.choices(openVaultHomePage: HomePage.none, current: .homePage) == all)
    }
}
