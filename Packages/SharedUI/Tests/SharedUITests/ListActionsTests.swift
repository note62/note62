import Foundation
import Testing
import VaultKit

@testable import SharedUI

/// What the lists of the iPad do with more notes, with a drop and with the undo (docs/09).
@MainActor
@Suite struct ListActionsTests {
    private func vaultFolder(archive: Bool = true) throws -> TempFolder {
        let folder = try TempFolder()
        try folder.write("A.md", "# A\n\nSee [[B]].\n")
        try folder.write("B.md", "# B\n")
        try folder.write("C.md", "# C\n")
        try folder.write("Work/Deep/E.md", "# E\n")
        try folder.write("Archive/B.md", "# other B\n")
        try folder.write("Secret.md.n62lock", "locked bytes")
        if archive { try Vault.open(at: folder.url).setFolderRole(.archive, to: "Archive") }
        return folder
    }

    private func read(_ folder: TempFolder, _ path: String) throws -> String {
        try String(contentsOf: folder.url.appendingPathComponent(path), encoding: .utf8)
    }

    @Test func theArchiveOfMoreNotesGoesOnPastOneFailureAndALockedNote() async throws {
        let folder = try vaultFolder()
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        // Archive has a B.md already, and the locked note cannot move while the notes are locked.
        let outcome = try #require(await session.archiveItems(["B.md", "C.md", "Secret.md.n62lock"]))
        #expect(outcome.done == ["C.md"])
        #expect(Set(outcome.failures.map(\.path)) == ["B.md", "Secret.md.n62lock"])
        #expect(outcome.failures.contains { $0.needsUnlock })
        #expect(folder.exists("Archive/C.md") && folder.exists("B.md") && folder.exists("Secret.md.n62lock"))
    }

    @Test func whatIsInTheArchiveAlreadyIsLeftAloneAndWithoutAnArchiveNothingIsDone() async throws {
        let folder = try vaultFolder()
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        let outcome = try #require(await session.archiveItems(["Archive/B.md"]))
        #expect(outcome.unchanged == ["Archive/B.md"] && outcome.failures.isEmpty)

        let other = try vaultFolder(archive: false)
        let without = try await makeIndexedSession(other)
        defer { without.stop() }
        #expect(await without.archiveItems(["C.md"]) == nil)
        #expect(other.exists("C.md"))
    }

    @Test func aDataFileIsNamedWhenItCannotBeArchived() async throws {
        let folder = try vaultFolder()
        try folder.write("Table.csv", "a,b\n")
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        let outcome = try #require(await session.archiveItems(["C.md", "Table.csv"]))
        #expect(outcome.done == ["C.md"] && outcome.failures.map(\.path) == ["Table.csv"])
        #expect(folder.exists("Table.csv"))
    }

    @Test func aFolderDroppedIntoItselfOrWhereItIsDoesNothing() async throws {
        let folder = try vaultFolder()
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        for target in ["Work", "Work/Deep", ""] {
            guard case .nothing = session.dropPlan([DraggedItem(vault: session.vault.id, path: "Work")], into: target)
            else {
                Issue.record("A drop of Work onto “\(target)” moves it")
                continue
            }
        }
        guard case .nothing = session.dropPlan([], into: "Work") else {
            Issue.record("An empty drop moves something")
            return
        }
    }

    @Test func aDropMovesOneItemThroughTheDialogAndASelectionAtOnce() async throws {
        let folder = try vaultFolder()
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        guard
            case .single(let model) = session.dropPlan(
                [DraggedItem(vault: session.vault.id, path: "C.md")], into: "Work")
        else {
            Issue.record("A single note has no dialog")
            return
        }
        #expect(model.destinationFolder == "Work" && model.autoSubmit)
        let dragged = DraggedItem(vault: session.vault.id, path: "C.md", selection: ["B.md", "C.md"])
        guard case .several(let paths) = session.dropPlan([dragged], into: "Work") else {
            Issue.record("A selection is moved one by one")
            return
        }
        #expect(Set(paths) == ["B.md", "C.md"])
    }

    @Test func everyItemOfADragWithMoreItemsMoves() async throws {
        let folder = try vaultFolder()
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        // Another finger added a second note to the drag.
        let items = ["B.md", "C.md"].map { DraggedItem(vault: session.vault.id, path: $0) }
        guard case .several(let paths) = session.dropPlan(items, into: "Work") else {
            Issue.record("Only the first dragged note moves")
            return
        }
        #expect(Set(paths) == ["B.md", "C.md"])
    }

    /// #1556: the tree of the Mac, with nothing selected and with a selection that has the paths of the other vault.
    @Test(arguments: [false, true])
    func theTreeOfTheMacTakesNothingFromAnotherVault(isSelected: Bool) async throws {
        let folder = try vaultFolder()
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        if isSelected { for path in ["B.md", "C.md"] { session.toggleSelection(path) } }
        guard case .nothing = session.treeDropPlan([DraggedItem(vault: UUID(), path: "C.md")], into: "Work") else {
            Issue.record("A note of another vault moves the one of the same name")
            return
        }
        // The same drag inside the vault moves the note, or the selection.
        switch session.treeDropPlan([DraggedItem(vault: session.vault.id, path: "C.md")], into: "Work") {
        case .single(let model): #expect(!isSelected && model.path == "C.md" && model.destinationFolder == "Work")
        case .several(let paths): #expect(isSelected && paths == ["B.md", "C.md"])
        case .nothing: Issue.record("A note of the vault does not move")
        }
    }

    @Test func aDragFromAWindowOfAnotherVaultMovesNothing() async throws {
        let folder = try vaultFolder()
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        // The other vault has notes of the same names.
        let single = DraggedItem(vault: UUID(), path: "C.md")
        let several = DraggedItem(vault: UUID(), path: "C.md", selection: ["B.md", "C.md"])
        for item in [single, several] {
            guard case .nothing = session.dropPlan([item], into: "Work") else {
                Issue.record("A note of another vault moves the one of the same name")
                continue
            }
        }
    }

    @Test func undoOfARenameRefusesWhenTheFileChangedMeanwhile() async throws {
        let folder = try vaultFolder()
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        _ = await session.moveItems(["B.md"], into: "Work")
        #expect(session.canUndoLatest && session.latestUndo == .refactor)
        try folder.write("A.md", "# A\n\nWritten meanwhile.\n")
        let failure = await session.undoLatest()
        #expect(failure != nil)
        #expect(folder.exists("Work/B.md") && !folder.exists("B.md"))
        #expect(try read(folder, "A.md") == "# A\n\nWritten meanwhile.\n")
    }

    @Test func theUndoOfASelectionStaysWhenNothingCouldBeRestored() async throws {
        let folder = try vaultFolder()
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        _ = await session.moveItemsToTrash(["B.md", "C.md"])
        // New files took both places.
        try folder.write("B.md", "new\n")
        try folder.write("C.md", "new\n")
        #expect(await session.undoLatest() != nil)
        #expect(session.lastTrashed?.itemCount == 2)
        try folder.remove("B.md")
        try folder.remove("C.md")
        #expect(await session.undoLatest() == nil)
        #expect(try read(folder, "B.md") == "# B\n")
    }

    @Test func theUndoOfOneItemGoesWhenItCannotBeRestored() async throws {
        let folder = try vaultFolder()
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        try await session.moveToTrash("C.md")
        try folder.write("C.md", "new\n")
        #expect(await session.undoLatest() != nil)
        #expect(session.lastTrashed == nil)
    }

    @Test func undoLatestTakesBackAMoveAndTheTrash() async throws {
        let folder = try vaultFolder()
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        _ = await session.moveItems(["C.md"], into: "Work")
        #expect(await session.undoLatest() == nil)
        #expect(folder.exists("C.md") && !folder.exists("Work/C.md"))
        try await session.moveToTrash("C.md")
        #expect(session.latestUndo == .trash)
        #expect(await session.undoLatest() == nil)
        #expect(folder.exists("C.md"))
        #expect(!session.canUndoLatest)
        #expect(await session.undoLatest() == nil)
    }
}
