import Foundation
import Testing
import VaultKit

@testable import SharedUI

/// Moving to the trash with tabs and several windows of one vault (docs/09, the Mac).
@MainActor
@Suite struct TrashOnMacTests {
    private func vaultFolder() throws -> TempFolder {
        let folder = try TempFolder()
        try folder.write("A.md", "# A\n")
        try folder.write("B.md", "# B\n")
        try folder.write("C.md", "# C\n")
        try folder.write("Work/D.md", "# D\n")
        try folder.write("Work/E.md", "# E\n")
        try folder.write("Secret.md.n62lock", "locked bytes")
        return folder
    }

    private func session(_ folder: TempFolder) async throws -> VaultSession {
        let session = VaultSession(
            vault: try Vault.open(at: folder.url), watcherBackend: .polling(interval: 0.1),
            autosaveDelay: .milliseconds(60), dayNotifications: NotificationCenter())
        await session.start()
        return session
    }

    private func tab(showing paths: String...) -> NoteTab {
        var history = NavigationHistory()
        for path in paths { history.visit(path) }
        return NoteTab(history: history)
    }

    // MARK: Tabs

    @Test func theTabOfATrashedNoteIsClosedAndTheNeighbourIsShown() async throws {
        let folder = try vaultFolder()
        let session = try await session(folder)
        defer { session.stop() }
        session.open("A.md")
        #expect(await eventually { session.openNote?.path == "A.md" })
        session.open("B.md", inNewTab: true)
        #expect(await eventually { session.openNote?.path == "B.md" })
        #expect(session.tabs.count == 2)
        _ = try await session.moveToTrash("B.md")
        #expect(session.tabs.map(\.path) == ["A.md"])
        #expect(session.activeTab?.path == "A.md")
        #expect(await eventually { session.openNote?.path == "A.md" })
    }

    @Test func aTabInTheBackgroundIsClosedToo() async throws {
        let folder = try vaultFolder()
        let session = try await session(folder)
        defer { session.stop() }
        session.open("A.md")
        session.open("B.md", inNewTab: true)
        session.open("C.md", inNewTab: true)
        #expect(await eventually { session.openNote?.path == "C.md" })
        _ = try await session.moveToTrash("B.md")
        #expect(session.tabs.map(\.path) == ["A.md", "C.md"])
        #expect(session.activeTab?.path == "C.md")
        #expect(session.openNote?.path == "C.md")
    }

    @Test func everyTabThatShowsTheNoteIsClosed() async throws {
        let folder = try vaultFolder()
        let session = try await session(folder)
        defer { session.stop() }
        session.open("A.md")
        #expect(await eventually { session.openNote?.path == "A.md" })
        session.tabs.append(tab(showing: "B.md"))
        session.tabs.append(tab(showing: "C.md", "B.md"))
        _ = try await session.moveToTrash("B.md")
        #expect(session.tabs.map(\.path) == ["A.md"])
    }

    @Test func theLastTabClosesToAnEmptyWindow() async throws {
        let folder = try vaultFolder()
        let session = try await session(folder)
        defer { session.stop() }
        session.open("B.md")
        #expect(await eventually { session.openNote?.path == "B.md" })
        _ = try await session.moveToTrash("B.md")
        #expect(session.tabs.isEmpty)
        #expect(session.activeTabID == nil)
        #expect(session.openNote == nil)
        #expect(session.openNotePath == nil)
    }

    @Test func aFolderClosesTheTabsOfItsNotes() async throws {
        let folder = try vaultFolder()
        let session = try await session(folder)
        defer { session.stop() }
        session.open("A.md")
        session.open("Work/D.md", inNewTab: true)
        session.open("Work/E.md", inNewTab: true)
        #expect(await eventually { session.openNote?.path == "Work/E.md" })
        _ = try await session.moveToTrash("Work")
        #expect(session.tabs.map(\.path) == ["A.md"])
        #expect(await eventually { session.openNote?.path == "A.md" })
    }

    @Test func theHistoryOfAnotherTabForgetsTheTrashedNote() async throws {
        let folder = try vaultFolder()
        let session = try await session(folder)
        defer { session.stop() }
        session.open("A.md")
        #expect(await eventually { session.openNote?.path == "A.md" })
        session.tabs.append(tab(showing: "A.md", "B.md", "C.md"))
        _ = try await session.moveToTrash("B.md")
        #expect(session.tabs.count == 2)
        #expect(session.tabs[1].history.entries.map(\.path) == ["A.md", "C.md"])
        #expect(session.tabs[1].path == "C.md")
    }

    // MARK: Windows

    @Test func theOtherWindowWritesWhatWasTypedAndLetsGoOfTheNote() async throws {
        let folder = try vaultFolder()
        let first = try await session(folder)
        let second = try await session(folder)
        defer {
            first.stop()
            second.stop()
        }
        first.open("A.md")
        #expect(await eventually { first.openNote?.path == "A.md" })
        second.open("B.md")
        #expect(await eventually { second.openNote?.path == "B.md" })
        let note = try #require(second.openNote)
        let buffer = RecordingBuffer()
        note.editor.attach(buffer)
        buffer.text += "typed in the other window\n"
        note.editor.userDidEdit()
        #expect(note.isDirty)
        let trashed = try await first.moveToTrash("B.md")
        let kept = try String(contentsOf: folder.url.appendingPathComponent(trashed.trashPath), encoding: .utf8)
        #expect(kept.contains("typed in the other window"))
        #expect(second.openNote == nil)
        #expect(second.tabs.isEmpty)
        #expect(second.root.item(at: "B.md") == nil)
        try await Task.sleep(for: .milliseconds(300))
        // No late save brought the note back.
        #expect(!folder.exists("B.md"))
    }

    @Test func aWindowThatCannotSaveRefusesTheMoveForAllWindows() async throws {
        let folder = try vaultFolder()
        let first = try await session(folder)
        let second = try await session(folder)
        defer {
            first.stop()
            second.stop()
        }
        second.open("B.md")
        #expect(await eventually { second.openNote?.path == "B.md" })
        let note = try #require(second.openNote)
        let buffer = RecordingBuffer()
        note.editor.attach(buffer)
        buffer.text += "mine\n"
        note.editor.userDidEdit()
        try folder.write("B.md", "# changed elsewhere, and longer\n")
        await #expect(throws: ItemError.unsavedConflict) { try await first.moveToTrash("B.md") }
        #expect(folder.exists("B.md"))
        #expect(second.openNote === note)
    }

    // MARK: Requests

    @Test func theRequestSaysWhatToAskBeforeAnythingMoves() async throws {
        let folder = try vaultFolder()
        let session = try await session(folder)
        defer { session.stop() }
        #expect(session.trashRequest(for: "A.md") == .go)
        #expect(session.trashRequest(for: "Work") == .confirmFolder(name: "Work", notes: 2))
        #expect(session.trashRequest(for: "Secret.md.n62lock") == .refused(.lockedNote))
        #expect(session.trashRequest(for: "Nope.md") == .refused(.notFound("Nope.md")))
        try folder.write("Vault/Inner.md.n62lock", "locked")
        try folder.write("Vault/Plain.md", "# P\n")
        await session.reload()
        #expect(session.trashRequest(for: "Vault") == .refused(.lockedNote))
        #expect(folder.exists("Vault/Plain.md"))
    }

    // MARK: Which change ⌘Z takes back

    @Test func theNewerOfTheTrashAndTheRenameIsTakenBackFirst() async throws {
        let folder = try vaultFolder()
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        #expect(session.latestUndo == nil)
        _ = try await session.moveToTrash("A.md")
        #expect(session.latestUndo == .trash)
        let rename = try #require(session.renameModel(for: "B.md"))
        rename.name = "Bee"
        await rename.submit()
        await rename.confirm()
        #expect(session.latestUndo == .refactor)
        try await session.undoLastRefactor()
        #expect(session.latestUndo == .trash)
        try await session.restoreLastTrashed()
        #expect(session.latestUndo == nil)
        let rename2 = try #require(session.renameModel(for: "C.md"))
        rename2.name = "Cee"
        await rename2.submit()
        await rename2.confirm()
        _ = try await session.moveToTrash("B.md")
        #expect(session.latestUndo == .trash)
    }
}
