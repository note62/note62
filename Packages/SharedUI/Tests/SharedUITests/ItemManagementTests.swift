import Foundation
import Testing
import VaultKit

@testable import SharedUI

@MainActor
@Suite struct ItemManagementTests {
    private func vaultFolder() throws -> TempFolder {
        let folder = try TempFolder()
        try folder.write("A.md", "# A\n\nSee [[B]].\n")
        try folder.write("B.md", "# B\n")
        try folder.write("Work/C.md", "# C\n")
        try folder.write("Work/Deep/D.md", "# D\n")
        try folder.write("Secret.md.n62lock", "locked bytes")
        return folder
    }

    private func session(
        _ folder: TempFolder, store: (any WorkspaceStore)? = nil, indexed: Bool = false
    ) async throws -> VaultSession {
        if indexed { return try await makeIndexedSession(folder) }
        let vault = try Vault.open(at: folder.url)
        let session = VaultSession(
            vault: vault, watcherBackend: .polling(interval: 0.1), autosaveDelay: .milliseconds(60),
            workspaceStore: store, dayNotifications: NotificationCenter())
        await session.start()
        return session
    }

    // MARK: Pins

    @Test func aNoteIsPinnedAndUnpinned() async throws {
        let folder = try vaultFolder()
        let session = try await session(folder)
        defer { session.stop() }
        session.setPinned("B.md", true)
        session.setPinned("Work/C.md", true)
        #expect(session.isPinned("B.md"))
        #expect(session.pinnedNotes == ["B.md", "Work/C.md"])
        session.setPinned("B.md", false)
        #expect(!session.isPinned("B.md"))
        #expect(session.pinnedNotes == ["Work/C.md"])
    }

    @Test func foldersAndMissingNotesAreNotPinned() async throws {
        let folder = try vaultFolder()
        let session = try await session(folder)
        defer { session.stop() }
        session.setPinned("Work", true)
        session.setPinned("Nope.md", true)
        #expect(session.pinnedNotes.isEmpty)
    }

    @Test func pinsComeBackWhenTheVaultIsOpenedAgain() async throws {
        let folder = try vaultFolder()
        let store = MemoryWorkspaceStore()
        let first = try await session(folder, store: store)
        first.setPinned("A.md", true)
        first.stop()
        let second = try await session(folder, store: store)
        defer { second.stop() }
        #expect(second.pinnedNotes == ["A.md"])
    }

    @Test func aWorkspaceSavedBeforeThePinsStillLoads() throws {
        let old = #"{"tabs":[],"expanded":["Work"]}"#
        let workspace = try JSONDecoder().decode(SavedWorkspace.self, from: Data(old.utf8))
        #expect(workspace.expanded == ["Work"])
        #expect(workspace.pinned.isEmpty)
    }

    @Test func aPinFollowsTheNoteWhenItIsRenamedOrMoved() async throws {
        let folder = try vaultFolder()
        let session = try await session(folder, indexed: true)
        defer { session.stop() }
        session.setPinned("B.md", true)
        let rename = try #require(session.renameModel(for: "B.md"))
        rename.name = "Bee"
        await rename.submit()
        await rename.confirm()
        #expect(session.pinnedNotes == ["Bee.md"])
        let move = try #require(session.moveModel(for: "Bee.md", into: "Work"))
        await move.submit()
        await move.confirm()
        #expect(session.pinnedNotes == ["Work/Bee.md"])
    }

    // MARK: Paths that changed

    @Test func aRenameAndItsUndoAreReportedAsMoves() async throws {
        let folder = try vaultFolder()
        let session = try await session(folder, indexed: true)
        defer { session.stop() }
        let before = session.pathChange.revision
        let rename = try #require(session.renameModel(for: "B.md"))
        rename.name = "Bee"
        await rename.submit()
        await rename.confirm()
        #expect(session.pathChange.revision > before)
        #expect(session.pathChange.moves == [PathChange.Move(from: "B.md", to: "Bee.md")])
        try await session.undoLastRefactor()
        #expect(session.pathChange.moves == [PathChange.Move(from: "Bee.md", to: "B.md")])
    }

    // MARK: Trash

    @Test func aNoteGoesToTheTrashOfTheVaultAndComesBack() async throws {
        let folder = try vaultFolder()
        let session = try await session(folder)
        defer { session.stop() }
        session.setPinned("Work/C.md", true)
        let trashed = try await session.moveToTrash("Work/C.md")
        #expect(trashed.path == "Work/C.md")
        #expect(!trashed.isFolder)
        #expect(trashed.name == "C")
        #expect(!folder.exists("Work/C.md"))
        #expect(folder.exists(trashed.trashPath))
        #expect(session.root.item(at: "Work/C.md") == nil)
        #expect(session.lastTrashed == trashed)
        #expect(session.pinnedNotes.isEmpty)
        #expect(session.pathChange.removed == ["Work/C.md"])

        try await session.restoreLastTrashed()
        #expect(folder.exists("Work/C.md"))
        #expect(!folder.exists(trashed.trashPath))
        #expect(session.root.item(at: "Work/C.md") != nil)
        #expect(session.lastTrashed == nil)
        // It was pinned before, so it is pinned again.
        #expect(session.pinnedNotes == ["Work/C.md"])
    }

    @Test func aFolderGoesToTheTrashWithItsNotes() async throws {
        let folder = try vaultFolder()
        let session = try await session(folder)
        defer { session.stop() }
        session.setPinned("Work/Deep/D.md", true)
        session.setExpanded("Work", true)
        let trashed = try await session.moveToTrash("Work")
        #expect(trashed.isFolder)
        #expect(!folder.exists("Work"))
        #expect(folder.exists(trashed.trashPath + "/Deep/D.md"))
        #expect(session.root.item(at: "Work") == nil)
        #expect(session.pinnedNotes.isEmpty)
        #expect(!session.expanded.contains("Work"))
        try await session.restoreLastTrashed()
        #expect(folder.exists("Work/Deep/D.md"))
        #expect(session.pinnedNotes == ["Work/Deep/D.md"])
    }

    @Test func theUndoRefusesWhenSomethingTookThePlace() async throws {
        let folder = try vaultFolder()
        let session = try await session(folder)
        defer { session.stop() }
        let trashed = try await session.moveToTrash("B.md")
        try folder.write("B.md", "# New B\n")
        await #expect(throws: ItemError.restoreTargetExists("B.md")) {
            try await session.restoreLastTrashed()
        }
        // Nothing was replaced, and the item is still in the trash.
        let current = try String(contentsOf: folder.url.appendingPathComponent("B.md"), encoding: .utf8)
        #expect(current == "# New B\n")
        #expect(folder.exists(trashed.trashPath))
    }

    @Test func theOpenNoteIsSavedAndClosedWhenItIsTrashed() async throws {
        let folder = try vaultFolder()
        let session = try await session(folder)
        defer { session.stop() }
        session.open("B.md")
        #expect(await eventually { session.openNote?.path == "B.md" })
        let note = try #require(session.openNote)
        let buffer = RecordingBuffer()
        note.editor.attach(buffer)
        buffer.text += "typed before the delete\n"
        note.editor.userDidEdit()
        #expect(note.isDirty)
        let trashed = try await session.moveToTrash("B.md")
        // What was typed is in the trashed file, the editor is closed, and the file did not come back.
        let kept = try String(contentsOf: folder.url.appendingPathComponent(trashed.trashPath), encoding: .utf8)
        #expect(kept.contains("typed before the delete"))
        // The window opens another note in its place (docs/09), never the trashed one.
        #expect(session.openNote?.path != "B.md")
        #expect(session.openNotePath != "B.md")
        try await Task.sleep(for: .milliseconds(300))
        #expect(!folder.exists("B.md"))
    }

    @Test func theOpenNoteOfATrashedFolderIsClosedToo() async throws {
        let folder = try vaultFolder()
        let session = try await session(folder)
        defer { session.stop() }
        session.open("Work/Deep/D.md")
        #expect(await eventually { session.openNote?.path == "Work/Deep/D.md" })
        _ = try await session.moveToTrash("Work")
        // Another note of the vault takes its place (docs/09), nothing of the folder stays open.
        let inFolder = { (path: String?) in path.map { VaultPath.isDescendant($0, of: "Work") } ?? false }
        #expect(!inFolder(session.openNote?.path))
        #expect(!inFolder(session.activeTab?.path))
        #expect(!inFolder(session.selection))
    }

    @Test func lockedNotesAreNotTrashed() async throws {
        let folder = try vaultFolder()
        let session = try await session(folder)
        defer { session.stop() }
        await #expect(throws: ItemError.lockedNote) { try await session.moveToTrash("Secret.md.n62lock") }
        #expect(folder.exists("Secret.md.n62lock"))
        try folder.write("Vault/Inner.md.n62lock", "locked")
        await session.reload()
        await #expect(throws: ItemError.lockedNote) { try await session.moveToTrash("Vault") }
        #expect(folder.exists("Vault/Inner.md.n62lock"))
    }

    @Test func aMissingItemIsReported() async throws {
        let folder = try vaultFolder()
        let session = try await session(folder)
        defer { session.stop() }
        await #expect(throws: ItemError.notFound("Nope.md")) { try await session.moveToTrash("Nope.md") }
        await #expect(throws: ItemError.notFound("")) { try await session.moveToTrash("") }
    }

    @Test func dismissingTheUndoKeepsTheItemInTheTrash() async throws {
        let folder = try vaultFolder()
        let session = try await session(folder)
        defer { session.stop() }
        let trashed = try await session.moveToTrash("B.md")
        session.dismissLastTrashed()
        #expect(session.lastTrashed == nil)
        #expect(folder.exists(trashed.trashPath))
    }

    @Test func aClosedNoteThatStillTriesToSaveIsWrittenBeforeItsFolderGoesToTheTrash() async throws {
        let folder = try vaultFolder()
        let session = try await session(folder)
        defer { session.stop() }
        session.open("Work/C.md")
        #expect(await eventually { session.openNote?.path == "Work/C.md" })
        let note = try #require(session.openNote)
        let buffer = RecordingBuffer()
        note.editor.attach(buffer)
        buffer.text += "late text\n"
        note.editor.userDidEdit()
        // As if it had been closed with a failed write: it is kept and keeps trying.
        session.unsavedClosedNotes.append(note)
        session.openNote = nil
        session.note = .none
        let trashed = try await session.moveToTrash("Work")
        let kept = try String(
            contentsOf: folder.url.appendingPathComponent(trashed.trashPath + "/C.md"), encoding: .utf8)
        #expect(kept.contains("late text"))
        #expect(session.unsavedClosedNotes.isEmpty)
        try await Task.sleep(for: .milliseconds(300))
        // The retry did not bring the note back.
        #expect(!folder.exists("Work"))
    }

    @Test func aClosedNoteThatCannotBeSavedRefusesTheDelete() async throws {
        let folder = try vaultFolder()
        let session = try await session(folder)
        defer { session.stop() }
        session.open("B.md")
        #expect(await eventually { session.openNote?.path == "B.md" })
        let note = try #require(session.openNote)
        let buffer = RecordingBuffer()
        note.editor.attach(buffer)
        buffer.text += "mine\n"
        note.editor.userDidEdit()
        try folder.write("B.md", "# changed elsewhere, and longer\n")
        session.unsavedClosedNotes.append(note)
        session.openNote = nil
        session.note = .none
        await #expect(throws: ItemError.unsavedConflict) { try await session.moveToTrash("B.md") }
        #expect(folder.exists("B.md"))
    }

    // MARK: Roles

    @Test func aFolderRoleComesBackWithTheFolder() async throws {
        let folder = try vaultFolder()
        let session = try await session(folder)
        defer { session.stop() }
        try session.vault.setFolderRole(.journal, to: "Work")
        #expect(session.vault.folderRoles[.journal] == "Work")
        _ = try await session.moveToTrash("Work")
        #expect(session.vault.folderRoles[.journal] == nil)
        try await session.restoreLastTrashed()
        #expect(session.vault.folderRoles[.journal] == "Work")
    }

    @Test func aRoleGivenToAnotherFolderMeanwhileStaysThere() async throws {
        let folder = try vaultFolder()
        let session = try await session(folder)
        defer { session.stop() }
        try session.vault.setFolderRole(.journal, to: "Work")
        _ = try await session.moveToTrash("Work")
        try folder.write("Diary/D.md", "# D\n")
        await session.reload()
        try session.vault.setFolderRole(.journal, to: "Diary")
        try await session.restoreLastTrashed()
        #expect(folder.exists("Work/C.md"))
        #expect(session.vault.folderRoles[.journal] == "Diary")
        #expect(session.vault.folderRoles.role(of: "Work") == nil)
    }

    @Test func aRoleSwitchedOffMeanwhileStaysOff() async throws {
        let folder = try vaultFolder()
        let session = try await session(folder)
        defer { session.stop() }
        try session.vault.setFolderRole(.journal, to: "Work")
        _ = try await session.moveToTrash("Work")
        try session.vault.setFolderRole(.journal, unused: true)
        try await session.restoreLastTrashed()
        #expect(session.vault.folderRoles[.journal] == nil)
        #expect(session.vault.folderRoles.isUnused(.journal))
    }

    // MARK: Undo

    @Test func theUndoGoesByItselfAfterAWhile() async throws {
        let folder = try vaultFolder()
        let session = try await session(folder)
        defer { session.stop() }
        session.items.undoDuration = .milliseconds(100)
        let trashed = try await session.moveToTrash("B.md")
        #expect(session.lastTrashed == trashed)
        #expect(await eventually { session.lastTrashed == nil })
        #expect(folder.exists(trashed.trashPath))
    }

    @Test func aNewDeleteKeepsItsUndoWhileAnOlderOneIsTakenBack() async throws {
        let folder = try vaultFolder()
        let session = try await session(folder)
        defer { session.stop() }
        _ = try await session.moveToTrash("A.md")
        let restoring = Task { try await session.restoreLastTrashed() }
        let second = try await session.moveToTrash("B.md")
        try await restoring.value
        #expect(session.lastTrashed == second)
        #expect(folder.exists("A.md"))
    }

    // MARK: Folder of a list

    @Test func theFolderOfAListFollowsMovesAndDeletes() {
        let renamed = PathChange(revision: 1, moves: [PathChange.Move(from: "Work", to: "Job")])
        #expect(renamed.followed(folder: "Work") == "Job")
        #expect(renamed.followed(folder: "Work/Deep") == "Job/Deep")
        #expect(renamed.followed(folder: "Workshop") == "Workshop")
        #expect(renamed.followed(folder: "") == "")
        let moved = PathChange(revision: 2, moves: [PathChange.Move(from: "Work/Deep", to: "Archive/Deep")])
        #expect(moved.followed(folder: "Work/Deep") == "Archive/Deep")
        #expect(moved.followed(folder: "Work") == "Work")
        let removed = PathChange(revision: 3, removed: ["Work/Deep"])
        #expect(removed.followed(folder: "Work/Deep") == "Work")
        #expect(removed.followed(folder: "Work/Deep/Deeper") == "Work")
        #expect(removed.followed(folder: "Work") == "Work")
        #expect(PathChange(revision: 4, removed: ["Work"]).followed(folder: "Work/Deep") == "")
    }

    // MARK: Recents and tabs

    @Test func theTrashedNoteLeavesTheRecentsAndTheHistory() async throws {
        let folder = try vaultFolder()
        let session = try await session(folder)
        defer { session.stop() }
        session.open("A.md")
        #expect(await eventually { session.openNote?.path == "A.md" })
        session.open("B.md")
        #expect(await eventually { session.openNote?.path == "B.md" })
        _ = try await session.moveToTrash("B.md")
        #expect(!session.recentPaths.contains("B.md"))
        // The tab that showed it is closed (docs/09); the notes of the other tabs stay.
        #expect(!session.tabs.contains { $0.path == "B.md" })
    }

    // MARK: Folders

    @Test func aNewFolderIsMadeInTheFolderAndTheNameIsCleaned() async throws {
        let folder = try vaultFolder()
        let session = try await session(folder)
        defer { session.stop() }
        let made = await session.createFolder(named: "Ideas/2026", in: "Work")
        #expect(made == "Work/Ideas2026")
        #expect(folder.exists("Work/Ideas2026"))
        let again = await session.createFolder(named: "Ideas2026", in: "Work")
        #expect(again == "Work/Ideas2026 2")
        let none = await session.createFolder(named: "  /: ", in: "Work")
        #expect(none == nil)
        await #expect(throws: ItemError.invalidName) { try await session.makeFolder(named: "  /: ", in: "Work") }
    }
}

@Suite struct PathChangeMemoryTests {
    private enum Tab: Hashable, Sendable { case notes, tasks, search }

    @Test func aRenamedNoteIsFollowedByEveryTab() {
        var memory = NoteTabMemory<Tab>()
        memory.record("A.md", for: .notes)
        memory.record("A.md", for: .search)
        memory.record("B.md", for: .tasks)
        memory.apply(PathChange(revision: 1, moves: [PathChange.Move(from: "A.md", to: "Z.md")]))
        #expect(memory.path(for: .notes) == "Z.md")
        #expect(memory.path(for: .search) == "Z.md")
        #expect(memory.path(for: .tasks) == "B.md")
    }

    @Test func aMovedFolderTakesTheNotesOfTheTabsAlong() {
        var memory = NoteTabMemory<Tab>()
        memory.record("Work/Deep/D.md", for: .notes)
        memory.record("Workshop/E.md", for: .tasks)
        memory.apply(PathChange(revision: 1, moves: [PathChange.Move(from: "Work", to: "Archive/Work")]))
        #expect(memory.path(for: .notes) == "Archive/Work/Deep/D.md")
        // A folder is not the prefix of a longer name.
        #expect(memory.path(for: .tasks) == "Workshop/E.md")
    }

    @Test func aTrashedFolderIsForgottenWithItsNotes() {
        var memory = NoteTabMemory<Tab>()
        memory.record("Work/C.md", for: .notes)
        memory.record("Work/Deep/D.md", for: .search)
        memory.record("Workshop/E.md", for: .tasks)
        memory.apply(PathChange(revision: 1, removed: ["Work"]))
        #expect(memory.path(for: .notes) == nil)
        #expect(memory.path(for: .search) == nil)
        #expect(memory.path(for: .tasks) == "Workshop/E.md")
    }

    @Test func aNoteIsOpenedAtItsNewPathWhenTheTabIsChosen() {
        var memory = NoteTabMemory<Tab>()
        memory.record("A.md", for: .tasks)
        memory.apply(PathChange(revision: 1, moves: [PathChange.Move(from: "A.md", to: "Dir/A.md")]))
        #expect(memory.noteToOpen(whenChoosing: .tasks, current: "B.md") == "Dir/A.md")
        #expect(memory.noteToOpen(whenChoosing: .tasks, current: "Dir/A.md") == nil)
    }
}
