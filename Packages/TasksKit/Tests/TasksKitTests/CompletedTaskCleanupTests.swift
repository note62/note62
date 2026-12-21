import Foundation
import Testing

@testable import TasksKit

/// Deleting the completed and cancelled tasks of a note (#1097): what goes, what stays, and that the rest of the
/// note stays byte for byte.
@Suite struct CompletedTaskCleanupTests {
    private func cleaned(_ text: String) -> String? { CompletedTaskCleanup.make(in: text)?.text }

    @Test func completedAndCancelledTasksGoTheRestStays() throws {
        let note = "# Plan\n- [ ] Buy milk\n- [x] Call Anna\n- [-] Old idea\n- [@] Write report\n- [~] Later\nEnd\n"
        let cleanup = try #require(CompletedTaskCleanup.make(in: note))
        #expect(cleanup.text == "# Plan\n- [ ] Buy milk\n- [@] Write report\n- [~] Later\nEnd\n")
        #expect(cleanup.count == 2)
        // Neighbouring tasks are one range.
        #expect(cleanup.ranges == [NSRange(location: 22, length: 31)])
    }

    @Test func nothingToDeleteIsNil() {
        #expect(CompletedTaskCleanup.make(in: "") == nil)
        #expect(CompletedTaskCleanup.make(in: "- [ ] a\n- [@] b\n- [~] c\nText - [x] no task\n") == nil)
    }

    @Test func aTaskGoesWithItsNestedLines() {
        let note = """
            - [x] Trip
              - [x] Tickets
              - plain item
                indented text

              more text after a blank line
            - [ ] Next

            """
        #expect(cleaned(note) == "- [ ] Next\n")
        #expect(CompletedTaskCleanup.make(in: note)?.count == 2)
    }

    @Test func aLazyContinuationLineGoesWithItsTask() {
        #expect(cleaned("- [x] Done\nlazy text\n\nParagraph\n") == "\nParagraph\n")
    }

    @Test func aTaskWithAnUnfinishedTaskUnderItStaysWithItsWholeSubtree() {
        // Open, in progress and postponed are unfinished: they protect every task above them, at any depth, and
        // nothing under a protected completed or cancelled task is deleted, not even a completed sibling.
        for state in [" ", "@", "~"] {
            let kept = "- [x] Parent\n  - [x] Done child\n  - [-] Child\n    - [\(state)] Grandchild\n"
            #expect(cleaned(kept + "- [x] Other\n") == kept)
        }
        let subtree = "- [x] A\n  - [x] B\n  - [ ] C\n"
        #expect(CompletedTaskCleanup.make(in: subtree) == nil)
    }

    @Test func underAnUnfinishedTaskTheCompletedSubtasksGo() {
        #expect(cleaned("- [ ] Parent\n  - [x] a\n  - [ ] b\n  - [-] c\n") == "- [ ] Parent\n  - [ ] b\n")
        #expect(cleaned("- [@] Parent\n  - [x] a\n    - [x] a1\n") == "- [@] Parent\n")
    }

    @Test func theCountHasNestedTasksButNotPlainItems() {
        let note = "- [x] a\n  - [x] b\n  - [-] c\n  - d\n- [-] e\n- [ ] f\n  - [x] g\n"
        #expect(CompletedTaskCleanup.make(in: note)?.count == 5)
    }

    @Test func tasksInCodeCommentsAndFrontmatterAreUntouched() {
        let note = """
            ---
            id: meeting
            list: |
              - [x] in frontmatter
            ---
            ```
            - [x] in code
            ```
                - [x] indented code
            %%
            - [x] in a comment
            %%
            - [x] real

            """
        #expect(cleaned(note) == String(note.dropLast("- [x] real\n".count)))
    }

    @Test func tasksInQuotesAndCalloutsGo() {
        let note = "> [!todo] List\n> - [x] a\n> - [ ] b\n> Quote text\n"
        #expect(cleaned(note) == "> [!todo] List\n> - [ ] b\n> Quote text\n")
    }

    @Test func lineEndingsStayAsTheyAre() {
        #expect(cleaned("- [ ] a\r\n- [x] b\r\n  - c\r\n# End") == "- [ ] a\r\n# End")
        #expect(cleaned("- [ ] a\r- [x] b\r# End\r") == "- [ ] a\r# End\r")
        // The last line without a line break: the note still ends without one.
        #expect(cleaned("- [ ] a\r\n- [x] b") == "- [ ] a")
        #expect(cleaned("- [ ] a\n- [x] b\n") == "- [ ] a\n")
        #expect(cleaned("- [x] b") == "")
    }

    @Test func neighbouringTasksAtTheEndOfANoteWithoutALineBreakGoTogether() throws {
        #expect(cleaned("- [x] a\n- [x] b") == "")
        #expect(cleaned("- [ ] k\n- [x] a\n- [-] b") == "- [ ] k")
        #expect(cleaned("- [ ] k\r\n- [x] a\r\n  - c\r\n- [x] b") == "- [ ] k")
        let ranges = try #require(CompletedTaskCleanup.make(in: "- [ ] k\n- [x] a\n- [x] b")).ranges
        #expect(ranges == [NSRange(location: 7, length: 16)])
    }

    @Test func aTaskThatLeavesACommentOpenStays() {
        // The `%%` on the task line opens a comment that goes on below the item: deleting the line would move every
        // comment after it, so the task stays with its subtree.
        let note = "- [x] done %%\nhidden\n%%\n- [ ] keep\n%%\n- [ ] secret\n%%\n"
        #expect(CompletedTaskCleanup.make(in: note) == nil)
        #expect(
            cleaned("- [x] done %%\nhidden\n%%\n- [x] other\n- [ ] keep\n") == "- [x] done %%\nhidden\n%%\n- [ ] keep\n"
        )
        // A comment that closes on the line or inside the item goes with it.
        #expect(cleaned("- [x] done %% note %%\n- [ ] keep\n") == "- [ ] keep\n")
        #expect(cleaned("- [x] done %%\n  note\n  %%\n- [ ] keep\n") == "- [ ] keep\n")
    }

    @Test func aCompletedOccurrenceOfARecurringTaskGoesTheNextOneStays() {
        let note =
            "- [ ] Water plants 📅 2026-12-28 every week\n"
            + "- [x] Water plants 📅 2026-12-21 every week done:2026-12-21\n"
        #expect(cleaned(note) == "- [ ] Water plants 📅 2026-12-28 every week\n")
    }

    @Test func theRangesAreTheDeletedText() throws {
        let note = "Intro 👋\n- [x] one\n- [ ] two\n- [-] three\n  - nested\n# Outro"
        let cleanup = try #require(CompletedTaskCleanup.make(in: note))
        let source = note as NSString
        #expect(cleanup.ranges.map { source.substring(with: $0) } == ["- [x] one\n", "- [-] three\n  - nested\n"])
        var rebuilt = note
        for range in cleanup.ranges.reversed() {
            rebuilt = (rebuilt as NSString).replacingCharacters(in: range, with: "")
        }
        #expect(rebuilt == cleanup.text)
    }
}
