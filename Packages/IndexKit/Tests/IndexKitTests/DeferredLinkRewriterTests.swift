import Foundation
import Testing

@testable import IndexKit

/// Replaying the moves of the deferred rewrite records on the text of a note that could not be read (docs/16).
struct DeferredLinkRewriterTests {
    typealias Move = DeferredLinkRewriter.Move

    private func rewriter(notes: [String], files: [String] = []) -> DeferredLinkRewriter {
        DeferredLinkRewriter(notes: notes.map { .init(path: $0) }, files: files)
    }

    @Test func renamedNoteLinkFollowsTheNewName() {
        let vault = rewriter(notes: ["Secret.md", "Beta.md"])
        let result = vault.rewrite(
            "See [[Alpha]] and [[Alpha#Part|text]] and [[Gamma]].\n", at: "Secret.md",
            steps: [[Move(from: "Alpha.md", to: "Beta.md")]])
        #expect(result.text == "See [[Beta]] and [[Beta#Part|text]] and [[Gamma]].\n")
        #expect(result.rewrittenLinkCount == 2)
        #expect(result.issues.isEmpty)
    }

    @Test func aMovedNoteThatIsGoneNowStillGetsItsLinksFixed() {
        // `Alpha.md` became `Beta.md`, which is in the trash now: the link follows the move as it did in plain notes,
        // so restoring the note reconnects it.
        let vault = rewriter(notes: ["Secret.md"], files: [])
        let steps = [[Move(from: "Alpha.md", to: "Beta.md")], [Move(from: "img.png", to: "pics/img.png")]]
        let result = vault.rewrite("See [[Alpha]] ![](img.png).\n", at: "Secret.md", steps: steps)
        #expect(result.text == "See [[Beta]] ![](pics/img.png).\n")
        #expect(result.isComplete)
        let again = vault.rewrite(result.text, at: "Secret.md", steps: steps)
        #expect(again.text == result.text)
    }

    @Test func aMovedFolderIsNotTakenForAMissingNote() {
        // The folder `Old.md` became `New.md`; `[[Old]]` is a link to the real `elsewhere/Old.md`.
        let vault = DeferredLinkRewriter(
            notes: [.init(path: "Secret.md"), .init(path: "elsewhere/Old.md")], files: [], folders: ["New.md"])
        let result = vault.rewrite("See [[Old]].\n", at: "Secret.md", steps: [[Move(from: "Old.md", to: "New.md")]])
        #expect(result.text == "See [[Old]].\n")
    }

    @Test func aRecreatedNameOnlyBlocksTheStepsThatAreReplayed() {
        // `A` became `B` (applied already), `A` was made again, then `X` became `Y`: the pending step is replayed.
        let vault = rewriter(notes: ["Secret.md", "A.md", "B.md", "Y.md"])
        let steps = [[Move(from: "A.md", to: "B.md")], [Move(from: "X.md", to: "Y.md")]]
        let result = vault.rewrite("See [[B]] and [[X]].\n", at: "Secret.md", steps: steps, appliedSteps: [0])
        #expect(result.isComplete)
        #expect(result.text == "See [[B]] and [[Y]].\n")
    }

    @Test func replayingTwiceChangesNothing() {
        let vault = rewriter(notes: ["Secret.md", "Beta.md"])
        let steps = [[Move(from: "Alpha.md", to: "Beta.md")]]
        let first = vault.rewrite("[[Alpha]] [x](Alpha.md)\n", at: "Secret.md", steps: steps)
        #expect(first.text == "[[Beta]] [x](Beta.md)\n")
        let second = vault.rewrite(first.text, at: "Secret.md", steps: steps)
        #expect(second.text == first.text)
        #expect(!second.isChanged)
    }

    @Test func replayKeepsALinkThatWasFixedAlreadyWhenTheNamesCollide() {
        // `A.md` became `B.md` while `folder/B.md` exists: `[[B]]` is the link that was fixed already, which the
        // progress of the note says. Read against the vault as it was before the move it points to `folder/B.md`,
        // which must not be "disambiguated" into `[[folder/B]]`.
        let vault = rewriter(notes: ["Secret.md", "B.md", "folder/B.md"])
        let steps = [[Move(from: "A.md", to: "B.md")]]
        let result = vault.rewrite("[[B]] and [x](B.md)\n", at: "Secret.md", steps: steps, appliedSteps: [0])
        #expect(result.text == "[[B]] and [x](B.md)\n")
        #expect(!result.isChanged)
    }

    @Test func anOriginalLinkToAnotherNoteKeepsItsTargetWhenTheNewNameCollides() {
        // The same text, `[[B]]`, in a note that the record was not applied to: it meant `folder/B.md`, and after the
        // rename `[[B]]` would resolve to the root `B.md`.
        let vault = rewriter(notes: ["Secret.md", "B.md", "folder/B.md"])
        let steps = [[Move(from: "A.md", to: "B.md")]]
        let result = vault.rewrite("[[B]] and [[A]]\n", at: "Secret.md", steps: steps)
        #expect(result.text == "[[folder/B]] and [[B]]\n")
        #expect(result.isComplete)
        #expect(result.issues.isEmpty)
    }

    @Test func aStepThatIsAppliedAlreadyIsSkippedAndTheNextOneStillRuns() {
        let vault = rewriter(notes: ["Secret.md", "Gamma.md"])
        let steps = [[Move(from: "Alpha.md", to: "Beta.md")], [Move(from: "Beta.md", to: "Gamma.md")]]
        #expect(vault.rewrite("[[Beta]]\n", at: "Secret.md", steps: steps, appliedSteps: [0]).text == "[[Gamma]]\n")
    }

    @Test func chainOfMovesGivesTheSameTextFromAnyStartingPoint() {
        let vault = rewriter(notes: ["Secret.md", "Gamma.md"])
        let steps = [[Move(from: "Alpha.md", to: "Beta.md")], [Move(from: "Beta.md", to: "Gamma.md")]]
        #expect(vault.rewrite("[[Alpha]]\n", at: "Secret.md", steps: steps).text == "[[Gamma]]\n")
        // the first rename was replayed already (another device, or an earlier unlock)
        #expect(vault.rewrite("[[Beta]]\n", at: "Secret.md", steps: steps).text == "[[Gamma]]\n")
        #expect(vault.rewrite("[[Gamma]]\n", at: "Secret.md", steps: steps).text == "[[Gamma]]\n")
    }

    @Test func renameAndUndoGiveTheOriginalName() {
        let vault = rewriter(notes: ["Secret.md", "Alpha.md"])
        let steps = [[Move(from: "Alpha.md", to: "Beta.md")], [Move(from: "Beta.md", to: "Alpha.md")]]
        let result = vault.rewrite("[[Alpha]]\n", at: "Secret.md", steps: steps)
        #expect(result.text == "[[Alpha]]\n")
    }

    @Test func movedAttachmentAndFolderPathsAreRewritten() {
        let vault = rewriter(
            notes: ["Secret.md", "new/Doc.md"], files: ["media/photo.png", "new/old.pdf"])
        let result = vault.rewrite(
            "![](pics/photo.png) [d](old/Doc.md) [[old/Doc]] [p](old/old.pdf)\n", at: "Secret.md",
            steps: [
                [Move(from: "pics/photo.png", to: "media/photo.png")], [Move(from: "old", to: "new")],
            ])
        #expect(result.text == "![](media/photo.png) [d](new/Doc.md) [[new/Doc]] [p](new/old.pdf)\n")
        #expect(result.issues.isEmpty)
    }

    @Test func linkToAnotherNoteStaysAndAliasLinksAreNotTouched() {
        let vault = DeferredLinkRewriter(
            notes: [.init(path: "Secret.md"), .init(path: "Beta.md", aliases: ["Nick"]), .init(path: "Other.md")],
            files: [])
        let text = "[[Nick]] [[Other]] [[Missing]]\n"
        let result = vault.rewrite(text, at: "Secret.md", steps: [[Move(from: "Alpha.md", to: "Beta.md")]])
        #expect(result.text == text)
    }

    @Test func brokenRelativePathOfAMovedNoteIsNotShifted() {
        // The note itself moved with its folder; a broken relative link is not guessed at (it would shift twice
        // when the text had the move replayed already).
        let vault = rewriter(notes: ["new/Secret.md"])
        let text = "[x](../missing.md)\n"
        let result = vault.rewrite(text, at: "new/Secret.md", steps: [[Move(from: "old", to: "new")]])
        #expect(result.text == text)
    }

    @Test func aNameUsedAgainAfterTheMoveIsNotRewrittenAndNotComplete() {
        // `A.md` was renamed to `B.md` and a new `A.md` was made: taking the move back gives two notes at `A.md`, so
        // `[[A]]` cannot be told to mean the old or the new one. The text stays and the records must stay too.
        let vault = rewriter(notes: ["Secret.md", "A.md", "B.md"])
        let result = vault.rewrite("[[A]] [x](A.md)\n", at: "Secret.md", steps: [[Move(from: "A.md", to: "B.md")]])
        #expect(result.text == "[[A]] [x](A.md)\n")
        #expect(!result.isComplete)
        #expect(!result.isChanged)
        #expect(result.issues.count == 1)
    }

    @Test func aCompleteReplayIsMarkedComplete() {
        let vault = rewriter(notes: ["Secret.md", "Beta.md"])
        #expect(
            vault.rewrite("[[Alpha]]\n", at: "Secret.md", steps: [[Move(from: "Alpha.md", to: "Beta.md")]]).isComplete)
    }

    @Test func withoutStepsTheTextIsKept() {
        let result = rewriter(notes: ["Secret.md"]).rewrite("[[A]]\n", at: "Secret.md", steps: [])
        #expect(result.text == "[[A]]\n")
    }
}
