import Foundation
import Testing
import VaultKit

@testable import SharedUI

/// The Home button of the ribbon (#1059): when it is shown and what it does. No window is opened.
@MainActor
@Suite struct HomeButtonTests {
    private func session(_ page: HomePage) async throws -> (VaultSession, TempFolder) {
        let folder = try TempFolder()
        try folder.write("A.md", "# A\n")
        try folder.write("Home.md", "# Home\n")
        let vault = try Vault.open(at: folder.url)
        try vault.setHomePage(page)
        let session = VaultSession(
            vault: vault, watcherBackend: .polling(interval: 0.1), autosaveDelay: .milliseconds(60))
        await session.start()
        await session.homeStartTask?.value
        return (session, folder)
    }

    @Test func noHomePageHasNoButton() async throws {
        let (session, folder) = try await session(.none)
        defer { session.stop(); withExtendedLifetime(folder) {} }
        #expect(session.homeButtonPath == nil)
        #expect(session.openHomeNote() == nil)
        #expect(session.tabs.isEmpty)
    }

    @Test func aHomeNoteHasTheButton() async throws {
        let (session, folder) = try await session(.note("Home.md"))
        defer { session.stop(); withExtendedLifetime(folder) {} }
        #expect(session.homeButtonPath == "Home.md")
    }

    @Test func aMissingHomeNoteHasNoButton() async throws {
        let (session, folder) = try await session(.note("Gone.md"))
        defer { session.stop(); withExtendedLifetime(folder) {} }
        #expect(session.homePageIsMissing)
        #expect(session.homeButtonPath == nil)
        #expect(session.openHomeNote() == nil)
    }

    @Test func theDailyNoteAsHomePageHasNoButton() async throws {
        let (session, folder) = try await session(.dailyNote)
        defer { session.stop(); withExtendedLifetime(folder) {} }
        #expect(session.homeButtonPath == nil)
    }

    @Test func theButtonFollowsTheSetting() async throws {
        let (session, folder) = try await session(.none)
        defer { session.stop(); withExtendedLifetime(folder) {} }
        #expect(session.homeButtonPath == nil)
        session.setHomePage(.note("Home.md"))
        #expect(session.homeButtonPath == "Home.md")
        session.setHomePage(.none)
        #expect(session.homeButtonPath == nil)
    }

    @Test func theButtonOpensTheNoteAndRevealsIt() async throws {
        let (session, folder) = try await session(.note("Home.md"))
        defer { session.stop(); withExtendedLifetime(folder) {} }
        session.open("A.md")
        #expect(session.activeTab?.path == "A.md")
        #expect(session.openHomeNote() == "Home.md")
        #expect(session.activeTab?.path == "Home.md")
        #expect(session.selection == "Home.md")
    }

    @Test func aTabWithTheHomeNoteIsActivatedNotDuplicated() async throws {
        let (session, folder) = try await session(.note("Home.md"))
        defer { session.stop(); withExtendedLifetime(folder) {} }
        session.open("Home.md")
        session.open("A.md", inNewTab: true)
        #expect(session.activeTab?.path == "A.md")
        #expect(session.openHomeNote() == "Home.md")
        #expect(session.activeTab?.path == "Home.md")
        let homeTabs = session.tabs.filter { $0.path == "Home.md" }.count
        #expect(homeTabs == 1)
    }
}
