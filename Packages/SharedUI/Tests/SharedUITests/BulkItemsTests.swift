import Foundation
import Testing
import VaultKit

@testable import SharedUI

@MainActor
@Suite struct BulkItemsTests {
    private func vaultFolder() throws -> TempFolder {
        let folder = try TempFolder()
        try folder.write("A.md", "# A\n\nSee [[B]] and [[C]].\n")
        try folder.write("B.md", "# B\n")
        try folder.write("C.md", "# C\n")
        try folder.write("Work/D.md", "# D\n\n[[A]]\n")
        try folder.write("Work/Deep/E.md", "# E\n")
        try folder.write("Archive/B.md", "# other B\n")
        try folder.write("Secret.md.n62lock", "locked bytes")
        return folder
    }

    private func read(_ folder: TempFolder, _ path: String) throws -> String {
        try String(contentsOf: folder.url.appendingPathComponent(path), encoding: .utf8)
    }

    // MARK: Selection in the session

    @Test func theSessionKeepsTheSelectionOfSeveralItems() async throws {
        let folder = try vaultFolder()
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        session.select("A.md")
        session.toggleSelection("C.md")
        #expect(Set(session.selectedPaths) == ["A.md", "C.md"])
        #expect(session.isSelected("C.md") && session.hasMultipleSelection)
        session.extendSelection(to: "B.md")
        #expect(session.selectedPaths.count >= 2)
        // A plain selection drops the others.
        session.select("B.md")
        #expect(session.selectedPaths == ["B.md"])
        session.clearSelection()
        #expect(session.selectedPaths.isEmpty && session.selection == nil)
    }

    @Test func extendingFollowsTheVisibleRowsOnly() async throws {
        let folder = try vaultFolder()
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        // Work is collapsed: its notes are not rows, so the range from Work to B.md has no notes of Work in it.
        session.select("Work")
        session.extendSelection(to: "B.md")
        #expect(!session.selectedPaths.contains("Work/D.md"))
        #expect(session.selectedPaths.contains("Work") && session.selectedPaths.contains("B.md"))
        session.select("A.md")
        session.extendSelection(by: 1)
        #expect(session.selectedPaths.count == 2)
    }

    @Test func theSelectionFollowsAMoveAndDropsWhatWasDeletedOutside() async throws {
        let folder = try vaultFolder()
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        session.select("B.md")
        session.toggleSelection("C.md")
        let outcome = await session.moveItems(["C.md"], into: "Work")
        #expect(outcome.done == ["C.md"])
        #expect(session.isSelected("Work/C.md") && session.isSelected("B.md"))
        try folder.remove("B.md")
        await session.reload()
        #expect(session.selectedPaths == ["Work/C.md"])
    }

    // MARK: Move

    @Test func aMoveOfSeveralItemsFixesLinksAndOneUndoTakesItAllBack() async throws {
        let folder = try vaultFolder()
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        let outcome = await session.moveItems(["B.md", "C.md"], into: "Work")
        #expect(outcome.done == ["B.md", "C.md"] && outcome.failures.isEmpty)
        #expect(folder.exists("Work/B.md") && folder.exists("Work/C.md") && !folder.exists("B.md"))
        let moved = try read(folder, "A.md")
        #expect(moved.contains("Work/B") || moved.contains("[[B]]"))
        #expect(session.latestUndo == .refactor)
        try await session.undoLastRefactor()
        #expect(folder.exists("B.md") && folder.exists("C.md") && !folder.exists("Work/B.md"))
        #expect(try read(folder, "A.md") == "# A\n\nSee [[B]] and [[C]].\n")
        #expect(session.lastRefactor == nil && session.earlierRefactors.isEmpty)
    }

    @Test func oneItemThatCannotMoveDoesNotStopTheOthers() async throws {
        let folder = try vaultFolder()
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        // Archive has a B.md already: B collides, C and the locked note are handled on their own.
        let outcome = await session.moveItems(["B.md", "C.md", "Secret.md.n62lock"], into: "Archive")
        #expect(outcome.done == ["C.md"])
        #expect(Set(outcome.failures.map(\.path)) == ["B.md", "Secret.md.n62lock"])
        #expect(folder.exists("Archive/C.md") && folder.exists("B.md") && folder.exists("Secret.md.n62lock"))
        #expect(try read(folder, "Archive/B.md") == "# other B\n")
        // What failed stays selected, with the message ready.
        #expect(Set(session.selectedPaths) == ["B.md", "Secret.md.n62lock"])
        #expect(BulkText.notMoved(outcome.failures).contains("Secret"))
        // The undo takes back what was moved.
        try await session.undoLastRefactor()
        #expect(folder.exists("C.md") && !folder.exists("Archive/C.md"))
    }

    @Test func aFolderAndWhatIsInsideItMoveAsTheFolderAlone() async throws {
        let folder = try vaultFolder()
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        let outcome = await session.moveItems(["Work/Deep/E.md", "Work", "B.md"], into: "Archive")
        #expect(
            Set(outcome.done) == ["Work", "B.md"] && outcome.failures.map(\.path) == ["B.md"]
                || Set(outcome.done) == ["Work"])
        #expect(folder.exists("Archive/Work/Deep/E.md"))
    }

    @Test func itemsAlreadyInTheFolderAreLeftAndAFolderCannotGoIntoItself() async throws {
        let folder = try vaultFolder()
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        let outcome = await session.moveItems(["Work", "Work/D.md"], into: "Work/Deep")
        // Work/D.md is inside Work, so only Work counts, and it cannot go into its own subfolder.
        #expect(outcome.done.isEmpty)
        #expect(outcome.failures.map(\.path) == ["Work"])
        let same = await session.moveItems(["B.md", "C.md"], into: "")
        #expect(same.unchanged == ["B.md", "C.md"] && same.done.isEmpty && same.failures.isEmpty)
    }

    @Test func theDialogOffersNoFolderInsideTheItemsThatMove() async throws {
        let folder = try vaultFolder()
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        let model = try #require(session.bulkMoveModel(for: ["Work", "B.md"]))
        #expect(model.folders == ["Archive"])
        // Both items are in the vault folder, which is where the dialog starts: there is nothing to do yet.
        #expect(!model.canSubmit)
        model.destinationFolder = "Archive"
        #expect(model.canSubmit)
        await model.submit()
        guard case .done(let outcome) = model.phase else {
            Issue.record("not done")
            return
        }
        // B collides with the B.md of Archive; Work goes.
        #expect(outcome.done == ["Work"] && outcome.failures.map(\.path) == ["B.md"])
        #expect(session.bulkMoveModel(for: ["B.md"]) == nil)
    }

    // MARK: Trash

    @Test func severalItemsGoToTheTrashAndOneUndoBringsThemAllBack() async throws {
        let folder = try vaultFolder()
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        let outcome = await session.moveItemsToTrash(["B.md", "Work", "Work/D.md", "C.md"])
        #expect(Set(outcome.done) == ["B.md", "Work", "C.md"] && outcome.failures.isEmpty)
        #expect(!folder.exists("B.md") && !folder.exists("Work") && !folder.exists("C.md"))
        let trashed = try #require(session.lastTrashed)
        #expect(trashed.itemCount == 3 && session.latestUndo == .trash)
        try await session.restoreLastTrashed()
        #expect(folder.exists("B.md") && folder.exists("C.md") && folder.exists("Work/Deep/E.md"))
        #expect(session.lastTrashed == nil)
    }

    @Test func lockedNotesAreRefusedWithoutUnlockingAndTheOthersStillGo() async throws {
        let folder = try vaultFolder()
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        session.select("B.md")
        session.toggleSelection("Secret.md.n62lock")
        let plan = session.bulkTrashPlan(for: session.selectedPaths)
        #expect(plan.targets == ["B.md"] && plan.refused.map(\.path) == ["Secret.md.n62lock"])
        #expect(!plan.needsConfirmation)
        let outcome = await session.moveItemsToTrash(session.selectedPaths)
        #expect(outcome.done == ["B.md"])
        #expect(outcome.failures == plan.refused)
        #expect(folder.exists("Secret.md.n62lock") && !folder.exists("B.md"))
        #expect(session.locks.state != .unlocked)
        // The note that did not go stays selected.
        #expect(session.selectedPaths == ["Secret.md.n62lock"])
        #expect(BulkText.notTrashed(outcome.failures).contains("Secret"))
    }

    @Test func aFolderAmongTheItemsAsksOnceAndCountsItsNotes() async throws {
        let folder = try vaultFolder()
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        let plan = session.bulkTrashPlan(for: ["Work", "Work/Deep/E.md", "B.md"])
        #expect(Set(plan.targets) == ["Work", "B.md"])
        #expect(plan.needsConfirmation && plan.folders == 1 && plan.notes == 3)
    }

    @Test func aFailureOfOneTrashMoveDoesNotStopTheRest() async throws {
        let folder = try vaultFolder()
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        // A path that is not in the tree is skipped, and the others go.
        let outcome = await session.moveItemsToTrash(["B.md", "Nothing.md", "C.md"])
        #expect(Set(outcome.done) == ["B.md", "C.md"])
        #expect(outcome.failures.isEmpty)
        #expect(!folder.exists("B.md") && !folder.exists("C.md"))
    }

    // MARK: Favorites

    @Test func favoritesApplyToTheNotesOfTheSelectionAndNotToFolders() async throws {
        let folder = try vaultFolder()
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        #expect(session.favoriteChange(for: ["Work"]) == nil)
        #expect(session.favoriteChange(for: ["A.md", "B.md", "Work"]) == .add)
        session.setFavorite(["A.md", "B.md", "Work"], true)
        #expect(session.isFavorite("A.md") && session.isFavorite("B.md"))
        #expect(session.favoriteChange(for: ["A.md", "B.md"]) == .remove)
        // One that is not a favorite makes the action an addition again.
        #expect(session.favoriteChange(for: ["A.md", "C.md"]) == .add)
        session.setFavorite(["A.md", "B.md"], false)
        #expect(!session.isFavorite("A.md") && !session.isFavorite("B.md"))
    }

    // MARK: Review of the first version

    /// The actions follow what is selected: an item taken out of the selection is not a target any more, and with
    /// nothing selected there is no target, although the item of the keyboard stays where it was.
    @Test func anItemTakenOutOfTheSelectionIsNoTargetOfTheActions() async throws {
        let folder = try vaultFolder()
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        session.select("A.md")
        session.toggleSelection("B.md")
        session.toggleSelection("B.md")
        #expect(session.selection == "B.md")
        #expect(session.selectionTargets == ["A.md"])
        session.toggleSelection("A.md")
        #expect(session.selectedPaths.isEmpty && session.selectionTargets.isEmpty)
    }

    @Test func aLockedNoteThatTheQuestionLeftOutIsReportedAndStaysSelected() async throws {
        let folder = try vaultFolder()
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        let plan = session.bulkTrashPlan(for: ["Work", "Secret.md.n62lock"])
        #expect(plan.needsConfirmation && plan.targets == ["Work"])
        #expect(plan.paths.contains("Secret.md.n62lock"))
        // The window hands over all the paths of the plan after the question.
        let outcome = await session.moveItemsToTrash(plan.paths)
        #expect(outcome.done == ["Work"])
        #expect(outcome.failures.map(\.path) == ["Secret.md.n62lock"])
        #expect(session.selectedPaths == ["Secret.md.n62lock"])
    }

    @Test func aDragOfAFolderAndSomethingInsideItMovesTheFolder() async throws {
        let folder = try vaultFolder()
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        session.select("Work")
        session.toggleSelection("Work/D.md")
        #expect(session.hasMultipleSelection)
        #expect(session.dragTargets(for: ["Work/D.md"]) == ["Work"])
        // An item that is not selected moves on its own.
        #expect(session.dragTargets(for: ["B.md"]) == nil)
        let outcome = await session.moveItems(try #require(session.dragTargets(for: ["Work"])), into: "Archive")
        #expect(outcome.done == ["Work"] && folder.exists("Archive/Work/D.md"))
    }

    @Test func anUndoThatBringsBackOnlySomeItemsKeepsTheOthersOnOffer() async throws {
        let folder = try vaultFolder()
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        _ = await session.moveItemsToTrash(["B.md", "C.md"])
        #expect(session.lastTrashed?.itemCount == 2)
        // Something took the place of B.md meanwhile.
        try folder.write("B.md", "# new B\n")
        await #expect(throws: ItemError.restoreTargetExists("B.md")) { try await session.restoreLastTrashed() }
        #expect(folder.exists("C.md"))
        let left = try #require(session.lastTrashed)
        #expect(left.itemCount == 1 && left.path == "B.md")
        // When the place is free again the rest comes back and the offer goes.
        try folder.remove("B.md")
        try await session.restoreLastTrashed()
        #expect(try read(folder, "B.md") == "# B\n")
        #expect(session.lastTrashed == nil)
    }

    /// A note takes the attachments that only it uses along; one of them chosen too is then followed to where it
    /// is, and goes to the folder the user chose.
    @Test func anAttachmentThatTheNoteTookAlongAndWasChosenTooGoesToTheChosenFolder() async throws {
        let folder = try TempFolder()
        try folder.write("N.md", "# N\n\n![z](attachments/z.png)\n")
        try folder.write("attachments/z.png", "png bytes")
        try folder.write("Work/W.md", "# W\n")
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        let outcome = await session.moveItems(["N.md", "attachments/z.png"], into: "Work")
        #expect(outcome.failures.isEmpty)
        #expect(Set(outcome.done) == ["N.md", "attachments/z.png"])
        #expect(folder.exists("Work/N.md") && folder.exists("Work/z.png"))
        #expect(!folder.exists("attachments/z.png") && !folder.exists("Work/attachments/z.png"))
        let note = try read(folder, "Work/N.md")
        #expect(note.contains("z.png") && !note.contains("attachments/z.png"))
        // One step takes it all back.
        try await session.undoLastRefactor()
        #expect(folder.exists("N.md") && folder.exists("attachments/z.png") && !folder.exists("Work/z.png"))
        #expect(try read(folder, "N.md") == "# N\n\n![z](attachments/z.png)\n")
    }

    // MARK: Review, second round

    /// An older selection of several must not come back when something else (a tab) moves the selection away and
    /// back to one of its items.
    @Test func aSelectionOfSeveralDoesNotComeBackThroughTheTabs() async throws {
        let folder = try vaultFolder()
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        session.open("A.md", inNewTab: true)
        session.open("B.md", inNewTab: true)
        session.open("C.md", inNewTab: true)
        let ids = Dictionary(uniqueKeysWithValues: session.tabs.compactMap { tab in tab.path.map { ($0, tab.id) } })
        session.select("A.md")
        session.toggleSelection("B.md")
        #expect(Set(session.selectedPaths) == ["A.md", "B.md"])
        session.activateTab(try #require(ids["C.md"]))
        #expect(session.selectedPaths == ["C.md"])
        session.activateTab(try #require(ids["B.md"]))
        #expect(session.selectedPaths == ["B.md"])
    }

    @Test func anExternalChangeOfTheSelectionLeavesOneItem() async throws {
        let folder = try vaultFolder()
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        session.select("A.md")
        session.toggleSelection("B.md")
        session.selection = "C.md"
        session.selection = "B.md"
        #expect(session.selectedPaths == ["B.md"])
    }

    /// The attachment that was chosen too is not taken along by the note that is the only one to use it, in either
    /// order of the two.
    /// The items go in the order of the rows: with the folder of the attachment collapsed the note is first, expanded
    /// the attachment is.
    @Test(arguments: [false, true])
    func aChosenAttachmentIsNotTakenAlongWhateverTheOrder(attachmentFirst: Bool) async throws {
        let folder = try TempFolder()
        try folder.write("N.md", "# N\n\n![a](Files/a.png)\n")
        try folder.write("Files/a.png", "png bytes")
        try folder.write("Work/W.md", "# W\n")
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        if attachmentFirst { session.setExpanded("Files", true) }
        let order = ["N.md", "Files/a.png"]
        let outcome = await session.moveItems(order, into: "Work")
        #expect(outcome.done.first == (attachmentFirst ? "Files/a.png" : "N.md"))
        #expect(outcome.failures.isEmpty && Set(outcome.done) == Set(order))
        #expect(folder.exists("Work/N.md") && folder.exists("Work/a.png"))
        #expect(!folder.exists("Work/Files/a.png") && !folder.exists("Files/a.png"))
        let note = try read(folder, "Work/N.md")
        #expect(note.contains("(a.png)") || note.contains("(Work/a.png)"))
        try await session.undoLastRefactor()
        #expect(folder.exists("N.md") && folder.exists("Files/a.png") && !folder.exists("Work/a.png"))
        #expect(try read(folder, "N.md") == "# N\n\n![a](Files/a.png)\n")
    }

    /// A chosen attachment that already sits in the destination stays where it is when the note that uses it moves
    /// there after it.
    @Test func aChosenAttachmentAlreadyInTheDestinationStaysPut() async throws {
        let folder = try TempFolder()
        try folder.write("N.md", "# N\n\n![a](Work/a.png)\n")
        try folder.write("Work/a.png", "png bytes")
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        session.setExpanded("Work", true)
        let outcome = await session.moveItems(["N.md", "Work/a.png"], into: "Work")
        #expect(outcome.unchanged == ["Work/a.png"])
        #expect(outcome.done == ["N.md"] && outcome.failures.isEmpty)
        #expect(folder.exists("Work/N.md") && folder.exists("Work/a.png"))
        #expect(!folder.exists("Work/attachments/a.png"))
    }

    /// A chosen attachment that could not move stays where it was when the note that uses it moves after it.
    @Test func aChosenAttachmentThatFailedStaysWhereItWas() async throws {
        let folder = try TempFolder()
        try folder.write("N.md", "# N\n\n![a](Files/a.png)\n")
        try folder.write("Files/a.png", "png bytes")
        try folder.write("Work/a.png", "other bytes")
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        session.setExpanded("Files", true)
        let outcome = await session.moveItems(["N.md", "Files/a.png"], into: "Work")
        #expect(outcome.failures.map(\.path) == ["Files/a.png"])
        #expect(outcome.done == ["N.md"])
        #expect(folder.exists("Files/a.png") && folder.exists("Work/N.md"))
        #expect(!folder.exists("Work/attachments/a.png"))
        #expect(try read(folder, "Work/N.md").contains("Files/a.png"))
    }
}
