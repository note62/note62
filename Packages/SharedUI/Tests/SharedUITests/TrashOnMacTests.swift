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

    @Test func theLastTabIsReplacedByAnotherNoteNotByAnEmptyWindow() async throws {
        let folder = try vaultFolder()
        let session = try await session(folder)
        defer { session.stop() }
        session.open("B.md")
        #expect(await eventually { session.openNote?.path == "B.md" })
        _ = try await session.moveToTrash("B.md")
        await session.emptyWindowTask?.value
        // The note of the closed tab is gone; the window opened another one (docs/09).
        #expect(session.tabs.count == 1)
        #expect(session.activeTab?.path != nil && session.activeTab?.path != "B.md")
        #expect(session.openNotePath != "B.md")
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
        #expect(second.openNote !== note)
        #expect(!second.tabs.contains { $0.path == "B.md" })
        #expect(second.root.item(at: "B.md") == nil)
        // Nothing is left to be saved, so no late save can bring the note back.
        #expect(!note.isDirty)
        #expect(second.unsavedClosedNotes.isEmpty)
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
        #expect(session.trashRequest(for: "Work") == .confirmFolder(name: "Work", notes: 2, attachments: 0))
        #expect(session.trashRequest(for: "Secret.md.n62lock") == .refused(.lockedNote))
        #expect(session.trashRequest(for: "Nope.md") == .refused(.notFound("Nope.md")))
        try folder.write("Vault/Inner.md.n62lock", "locked")
        try folder.write("Vault/Plain.md", "# P\n")
        await session.reload()
        #expect(session.trashRequest(for: "Vault") == .refused(.lockedNote))
        #expect(folder.exists("Vault/Plain.md"))
    }

    @Test func theFolderQuestionCountsNotesAndOtherFilesApart() async throws {
        let folder = try vaultFolder()
        try folder.write("Work/Deep/picture.png", "png")
        try folder.write("Work/Deep/F.md", "# F\n")
        let session = try await session(folder)
        defer { session.stop() }
        #expect(session.noteCount(in: "Work") == 3)
        #expect(session.attachmentCount(in: "Work") == 1)
        #expect(session.trashRequest(for: "Work") == .confirmFolder(name: "Work", notes: 3, attachments: 1))
    }

    // MARK: Locking and moving at the same time

    @Test func aNoteThatIsBeingLockedInAnotherWindowIsNotMoved() async throws {
        let folder = try vaultFolder()
        let first = try await session(folder)
        let second = try await session(folder)
        defer {
            first.stop()
            second.stop()
        }
        first.pathsBeingLocked.insert("B.md")
        #expect(second.trashRequest(for: "B.md") == .refused(.beingLocked))
        await #expect(throws: ItemError.beingLocked) { try await second.moveToTrash("B.md") }
        await #expect(throws: ItemError.beingLocked) { try await first.moveToTrash("B.md") }
        #expect(folder.exists("B.md"))
        // A folder that holds the note waits as well; another note does not.
        first.pathsBeingLocked.insert("Work/D.md")
        #expect(second.trashRequest(for: "Work") == .refused(.beingLocked))
        #expect(second.trashRequest(for: "Work/E.md") == .go)
        first.pathsBeingLocked.removeAll()
        #expect(second.trashRequest(for: "B.md") == .go)
    }

    @Test func anItemThatIsOnItsWayToTheTrashIsNotOpenedOrMovedAgain() async throws {
        let folder = try vaultFolder()
        let first = try await session(folder)
        let second = try await session(folder)
        defer {
            first.stop()
            second.stop()
        }
        first.items.beingTrashed.insert("B.md")
        second.items.beingTrashed.insert("B.md")
        second.open("B.md")
        #expect(second.openNotePath == nil)
        #expect(second.tabs.isEmpty)
        #expect(first.trashRequest(for: "B.md") == .refused(.beingMoved))
        await #expect(throws: ItemError.beingMoved) { try await first.moveToTrash("B.md") }
        #expect(folder.exists("B.md"))
    }

    @Test func aFolderOnItsWayToTheTrashHoldsWhatLiesInIt() async throws {
        let folder = try vaultFolder()
        try folder.write("Workshop/F.md", "# F\n")
        let first = try await session(folder)
        let second = try await session(folder)
        defer {
            first.stop()
            second.stop()
        }
        first.items.beingTrashed.insert("Work")
        second.items.beingTrashed.insert("Work")
        #expect(second.isHeldByMove("Work/D.md"))
        #expect(second.isHeldByMove("Work"))
        #expect(!second.isHeldByMove("Workshop/F.md"))
        #expect(!second.isHeldByMove("A.md"))
        second.open("Work/D.md")
        second.navigate(to: "Work/D.md")
        #expect(second.openNotePath == nil)
        #expect(second.tabs.isEmpty)
        // Nothing is created in it either.
        #expect(await second.createNote(named: "New", in: "Work") == nil)
        await #expect(throws: ItemError.beingMoved) { try await second.makeFolder(named: "Sub", in: "Work") }
        #expect(!folder.exists("Work/New.md"))
        // A folder whose name only starts the same is free.
        second.open("Workshop/F.md")
        #expect(await eventually { second.openNote?.path == "Workshop/F.md" })
    }

    @Test func aNoteBeingLockedHoldsItselfOnly() async throws {
        let folder = try vaultFolder()
        let session = try await session(folder)
        defer { session.stop() }
        session.pathsBeingLocked.insert("Work/D.md")
        #expect(session.isHeldByMove("Work/D.md"))
        #expect(!session.isHeldByMove("Work/E.md"))
        #expect(!session.isHeldByMove("Work"))
    }

    @Test func theItemIsFreeAgainAfterTheMove() async throws {
        let folder = try vaultFolder()
        let first = try await session(folder)
        let second = try await session(folder)
        defer {
            first.stop()
            second.stop()
        }
        _ = try await first.moveToTrash("B.md")
        #expect(first.items.beingTrashed.isEmpty)
        #expect(second.items.beingTrashed.isEmpty)
        try await first.restoreLastTrashed()
        first.open("B.md")
        #expect(await eventually { first.openNote?.path == "B.md" })
    }

    // MARK: Which change ⌘Z takes back

    @Test func theNewerOfTheTrashAndTheRenameIsTheOnlyWayBack() async throws {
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
        // The rename replaced the offer of the trash.
        #expect(session.latestUndo == .refactor)
        #expect(session.lastTrashed == nil)
        _ = try await session.moveToTrash("C.md")
        // And the other way round: the older rename is not offered again when the trash bar is gone.
        #expect(session.latestUndo == .trash)
        #expect(session.lastRefactor == nil)
        session.dismissLastTrashed()
        #expect(session.latestUndo == nil)
    }
}
