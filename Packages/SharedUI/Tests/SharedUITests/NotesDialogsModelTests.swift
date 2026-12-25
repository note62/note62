import Testing

@testable import SharedUI

@MainActor @Suite struct NotesDialogsModelTests {
    @Test func theNewFolderQuestionRemembersItsFolder() {
        let model = NotesDialogsModel()
        model.askNewFolder(in: "Projects")
        #expect(model.isAskingFolderName)
        #expect(model.newFolderParent == "Projects")
    }

    @Test func theSelectionStartsWithOneNoteAndEndsEmpty() {
        let model = NotesDialogsModel()
        model.startSelecting(with: "a.md")
        #expect(model.isSelecting)
        #expect(model.picked == ["a.md"])
        model.finishSelecting()
        #expect(!model.isSelecting)
        #expect(model.picked.isEmpty)
        #expect(model.moving == nil)
    }

    @Test func whatCouldNotBeHandledStaysPickedAndIsNamed() {
        let model = NotesDialogsModel()
        model.startSelecting(with: "a.md")
        var outcome = BulkOutcome()
        outcome.done = ["a.md"]
        outcome.failures = [BulkFailure(path: "b.md", name: "b", reason: .item(.lockedNote))]
        model.done(outcome) { "not moved: \($0.count)" }
        #expect(model.isSelecting)
        #expect(model.picked == ["b.md"])
        #expect(model.failure == "not moved: 1")
    }

    @Test func aChangeWithoutFailuresEndsTheSelection() {
        let model = NotesDialogsModel()
        model.startSelecting(with: "a.md")
        var outcome = BulkOutcome()
        outcome.done = ["a.md"]
        model.done(outcome) { _ in "unused" }
        #expect(!model.isSelecting)
        #expect(model.failure == nil)
    }
}
