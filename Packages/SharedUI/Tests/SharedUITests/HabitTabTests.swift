import Foundation
import Testing
import VaultKit

@testable import SharedUI

/// The detail of a habit is what a tab shows (#1052, docs/09).
@MainActor
@Suite struct HabitTabTests {
    private func folder() throws -> TempFolder {
        let folder = try TempFolder()
        for name in ["Run", "Read"] {
            try folder.write("\(name).md", "---\nhabit: every day\n---\n## !record\n")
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

    @Test func theNextHabitTakesTheTabAndBackReturns() async throws {
        let folder = try folder()
        let session = try await session(folder)
        defer { session.stop() }
        session.open("Note.md")
        session.showHabit(atPath: "Run.md")
        #expect(session.shownHabitPath == "Run.md")
        #expect(session.tabs.count == 2)
        #expect(session.openNote == nil)
        #expect(session.activeContent == .taskView)

        session.showHabit(atPath: "Read.md")
        #expect(session.shownHabitPath == "Read.md")
        #expect(session.tabs.count == 2)
        session.goBack()
        #expect(session.shownHabitPath == "Run.md")
        session.goForward()
        #expect(session.shownHabitPath == "Read.md")

        session.showHabit(atPath: "Read.md")
        #expect(session.tabs.count == 2)
    }

    @Test func openingTheNoteFromTheDetailKeepsTheDetailAndWhatIsTyped() async throws {
        let folder = try folder()
        let session = try await session(folder)
        defer { session.stop() }
        session.showHabit(atPath: "Run.md")
        session.open("Run.md")
        #expect(await eventually { session.openNote?.path == "Run.md" })
        #expect(session.shownHabitPath == nil)
        // A plain opening goes to the temporary tab; the tab of the detail stays.
        #expect(session.tabs.map(\.view?.habitPath) == ["Run.md", nil])
        let editor = try #require(session.openNote?.editor)
        #expect(editor.applyTextChange(to: editor.text + "\nTyped.\n"))

        session.showHabit(atPath: "Read.md")
        #expect(session.shownHabitPath == "Read.md")
        #expect(try session.vault.readNote(at: "Run.md").contains("Typed."))
        // A tab that shows the habit already is activated.
        session.showHabit(atPath: "Read.md")
        #expect(session.tabs.count == 3)
        session.showTaskView(.today)
        #expect(session.shownHabitPath == nil)
    }

    @Test func aRenameIsFollowedAndARestoredWindowShowsTheHabit() async throws {
        let folder = try folder()
        let store = MemoryWorkspaceStore()
        let first = try await session(folder, store: store)
        first.showHabit(atPath: "Run.md")
        first.remapPaths([(from: "Run.md", to: "Jog.md")])
        #expect(first.shownHabitPath == "Jog.md")
        first.stop()

        try FileManager.default.moveItem(
            at: folder.url.appendingPathComponent("Run.md"), to: folder.url.appendingPathComponent("Jog.md"))
        let second = try await session(folder, store: store)
        defer { second.stop() }
        #expect(second.shownHabitPath == "Jog.md")
        second.stop()

        try FileManager.default.removeItem(at: folder.url.appendingPathComponent("Jog.md"))
        let third = try await session(folder, store: store)
        defer { third.stop() }
        #expect(third.shownHabitPath == nil)
    }

    @Test func aLockedHabitKeepsItsPlaceInTheHistory() {
        var history = NavigationHistory()
        history.visit(view: .habit("Run.md"))
        history.replacePath("Run.md", with: "Run.md.n62lock")
        #expect(history.current?.view == .habit("Run.md.n62lock"))
        history.visit("Note.md")
        #expect(!history.canGoBack { $0 == "Note.md" }, "a habit whose note is gone is skipped")
        #expect(history.canGoBack { _ in true })
    }
}
