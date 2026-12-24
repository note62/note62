import Foundation
import Observation
import Testing
import VaultKit

@testable import SharedUI

/// Which note icons of the ribbon are lit (#1208): Home and Daily Note. No window is opened.
@MainActor
@Suite struct RibbonNoteTests {
    /// Noon of a day in December 2026.
    private static let today = Date(timeIntervalSince1970: 1_796_904_000)
    private static let tomorrow = today.addingTimeInterval(86_400)

    private func session(home: HomePage = .note("Home.md")) async throws -> (VaultSession, TempFolder) {
        let folder = try TempFolder()
        try folder.write("A.md", "# A\n")
        try folder.write("Home.md", "# Home\n")
        try Vault.open(at: folder.url).setHomePage(home)
        let session = try await makeIndexedSession(folder)
        await session.homeStartTask?.value
        session.now = { Self.today }
        return (session, folder)
    }

    private func dailyPath(_ session: VaultSession, _ date: Date) -> String {
        DailyNote.path(for: date, settings: session.settings)
    }

    private func finish(_ session: VaultSession, _ folder: TempFolder) {
        session.stop()
        withExtendedLifetime(folder) {}
    }

    @Test func homeIsLitWhileTheActiveTabShowsTheHomeNote() async throws {
        let (session, folder) = try await session()
        defer { finish(session, folder) }
        session.open("A.md")
        #expect(!session.isHomeNoteShown)
        session.open("Home.md")
        #expect(session.isHomeNoteShown)
        #expect(!session.isTodaysNoteShown)
    }

    @Test func aTabInTheBackgroundDoesNotCount() async throws {
        let (session, folder) = try await session()
        defer { finish(session, folder) }
        session.open("Home.md")
        session.open("A.md", inNewTab: true)
        #expect(!session.isHomeNoteShown)
    }

    @Test func aViewAndAnEmptyWindowAreNotLit() async throws {
        let (session, folder) = try await session()
        defer { finish(session, folder) }
        session.open("Home.md")
        session.openInTab(.tasks(.today))
        #expect(!session.isHomeNoteShown)
        for tab in session.tabs { session.closeTab(tab.id) }
        #expect(session.tabs.isEmpty)
        #expect(!session.isHomeNoteShown)
        #expect(!session.isTodaysNoteShown)
    }

    /// A case-sensitive volume can hold both `Home.md` and `home.md`: they are two notes, as for the tabs.
    @Test func aPathThatDiffersInCaseOnlyIsAnotherNote() async throws {
        let (session, folder) = try await session()
        defer { finish(session, folder) }
        session.open("Home.md")
        // The test volume cannot hold both files: the tab is told it shows the other one.
        session.note = .loading(path: "home.md")
        #expect(!session.isHomeNoteShown)
    }

    @Test func aFileFromOutsideTheVaultIsNotLit() async throws {
        let (session, folder) = try await session()
        defer { finish(session, folder) }
        let outside = try TempFolder()
        try outside.write("Loose.md", "# Loose\n")
        session.open("Home.md")
        _ = await session.showExternalFile(outside.url.appendingPathComponent("Loose.md"))
        #expect(session.externalFile != nil)
        #expect(!session.isHomeNoteShown)
    }

    @Test func homeFollowsARenameAndAChangeOfTheHomePage() async throws {
        let (session, folder) = try await session()
        defer { finish(session, folder) }
        session.open("Home.md")
        let rename = try #require(session.renameModel(for: "Home.md"))
        rename.name = "Start"
        await rename.submit()
        if case .preview = rename.phase { await rename.confirm() }
        #expect(session.openNotePath == "Start.md")
        #expect(session.isHomeNoteShown)
        session.setHomePage(.note("A.md"))
        #expect(!session.isHomeNoteShown)
        session.open("A.md")
        #expect(session.isHomeNoteShown)
        session.setHomePage(.none)
        #expect(!session.isHomeNoteShown)
    }

    @Test func theDailyNoteOfTodayIsLitHoweverItWasOpened() async throws {
        let (session, folder) = try await session(home: .none)
        defer { finish(session, folder) }
        let path = try #require(await session.openDailyNote())
        #expect(path == dailyPath(session, Self.today))
        #expect(session.isTodaysNoteShown)
        session.open("A.md")
        #expect(!session.isTodaysNoteShown)
        session.open(path)
        #expect(session.isTodaysNoteShown)
        _ = await session.openDailyNote(for: Self.tomorrow)
        #expect(!session.isTodaysNoteShown)
    }

    @Test func aLockedDailyNoteOfTodayIsLit() async throws {
        let (session, folder) = try await session(home: .none)
        defer { finish(session, folder) }
        let path = dailyPath(session, Self.today) + ".n62lock"
        try folder.write(path, "not a real locked file")
        #expect(await eventually { session.root.item(at: path) != nil })
        session.open(path)
        #expect(session.openNotePath == path)
        #expect(session.isTodaysNoteShown)
    }

    @Test func theDailyNoteStopsBeingLitAtMidnight() async throws {
        let (session, folder) = try await session(home: .none)
        defer { finish(session, folder) }
        _ = await session.openDailyNote()
        let changed = DayChangeFlag()
        withObservationTracking {
            #expect(session.isTodaysNoteShown)
        } onChange: {
            changed.raise()
        }
        session.now = { Self.tomorrow }
        session.dayNotifications.post(name: .NSCalendarDayChanged, object: nil)
        #expect(await eventually { changed.isRaised })
        #expect(!session.isTodaysNoteShown)
    }
}

private final class DayChangeFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var raised = false

    var isRaised: Bool { lock.withLock { raised } }

    func raise() { lock.withLock { raised = true } }
}
