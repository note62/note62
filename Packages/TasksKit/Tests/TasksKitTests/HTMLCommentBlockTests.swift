import Testing

@testable import TasksKit

// A multi-line `<!-- -->` HTML block holds no tasks (the same rule as in `MarkdownKit`).

@Suite struct HTMLCommentBlockTests {
    private func lines(_ text: String) -> [Int] { TaskItem.parseAll(in: text).map(\.lineNumber) }

    @Test func taskInACommentIsNoTask() {
        #expect(lines("<!-- table\n- [ ] a\n-->\n- [ ] b\n") == [3])
        #expect(lines("<!-- one line -->\n- [ ] b\n") == [1])
        #expect(lines("<!-- a --> - [ ] not a task\n- [ ] b\n") == [1])
    }

    @Test func unclosedCommentRunsToTheEnd() {
        #expect(lines("- [ ] a\n\n<!-- open\n- [ ] b\n- [ ] c\n") == [0])
    }

    @Test func commentInterruptsAParagraphAndEndsWithItsContainer() {
        #expect(lines("text\n<!--\n- [ ] a\n-->\n- [ ] b\n") == [4])
        #expect(lines("> <!-- q\n> - [ ] a\n\n- [ ] b\n") == [3])
        #expect(lines("- [ ] a\n  <!-- c\n  - [ ] x\n\n  more\n  -->\n- [ ] b\n") == [0, 6])
    }

    @Test func commentAfterATaskBelongsToIt() {
        let tasks = TaskItem.parseAll(in: "- [ ] a\n  <!-- note\n  more\n  -->\n  text\n")
        #expect(tasks.count == 1)
        #expect(tasks[0].attachedText.map(\.lineNumber) == [1, 2, 3, 4])
    }

    @Test func commentAfterADefinitionOpenerIsNotItsDestination() {
        #expect(lines("[ref]:\n<!--note>\n- [ ] phantom\n-->\n- [ ] real\n") == [4])
        #expect(lines("[ref]: /url\n<!--note>\n- [ ] phantom\n-->\n- [ ] real\n") == [4])
    }

    @Test func percentMarkersInsideAreNothing() {
        // The `%%` is no comment opener, so the task after the block is read.
        #expect(lines("<!-- a %%\n-->\n- [ ] b\n") == [2])
    }
}
