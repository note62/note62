// swiftlint:disable identifier_name

import Testing

@testable import TasksKit

private func task(_ line: String) -> TaskItem {
    TaskItem.parse(line: line) ?? TaskItem.parse(line: "- [ ] x")!
}

private func date(_ s: String) -> TaskDate { TaskDate(s)! }

private func due(_ s: String, _ h: Int? = nil, _ m: Int = 0) -> TaskDue {
    TaskDue(date: date(s), time: h.flatMap { TaskTime(hour: $0, minute: m) })
}

// MARK: Review round 2

@Test func multilineCommentParity() {
    let note = "%%\n- [ ] hidden one\n%% between %%\n- [ ] hidden two\n%%\n- [ ] visible\n"
    #expect(TaskItem.parseAll(in: note).map(\.text) == ["visible"])
    #expect(TaskItem.edit(in: note, line: 3) { $0.setPriority(.low) } == nil)
}

@Test func commentOpenedAfterCheckboxHidesTokens() {
    let note = "- [ ] visible %% @2026-12-11\nstill comment\n%%\n- [ ] next\n"
    let tasks = TaskItem.parseAll(in: note)
    #expect(tasks.map(\.text).first?.hasPrefix("visible") == true)
    #expect(tasks[0].due == nil)
    #expect(tasks.count == 2)
    var first = tasks[0]
    first.setDue(due("2026-01-02"))
    // the new token goes before the comment, the comment itself is untouched
    #expect(first.source == "- [ ] visible @2026-01-02 %% @2026-12-11")
    first.setPriority(.high)
    #expect(first.source == "- [ ] visible @2026-01-02 !!! %% @2026-12-11")
    first.setDue(nil)
    #expect(first.source == "- [ ] visible !!! %% @2026-12-11")
    // trailing block ID inside the comment is not an ID
    let withID = TaskItem.parseAll(in: "- [ ] a %% x ^id\ny\n%%\n")
    #expect(withID[0].blockID == nil)
}

@Test func unclosedCommentOnTaskLineStaysText() {
    let tasks = TaskItem.parseAll(in: "- [ ] a %% @2026-12-11\n- [ ] b\n")
    #expect(tasks.count == 2)
    #expect(tasks[0].due == due("2026-12-11"))
}

@Test func indentedCodeBlocks() {
    let note = "    - [ ] code sample\n\n- [ ] real\n\n# h\n\n\tcode too\n\t- [ ] tab code\n- [ ] after\n"
    #expect(TaskItem.parseAll(in: note).map(\.text) == ["real", "after"])
    // nested subtasks stay tasks, deeper indentation after a blank line inside a list is code
    let nested = "- [ ] parent\n\n    - [ ] child\n\n          - [ ] code\n"
    let tasks = TaskItem.parseAll(in: nested)
    #expect(tasks.map(\.text) == ["parent", "child"])
    #expect(tasks[1].parentIndex == 0)
    // indented 4+ right after a paragraph is its continuation (CommonMark), not a list item or code
    #expect(TaskItem.parseAll(in: "text\n    - [ ] a\n").isEmpty)
    #expect(TaskItem.parseAll(in: "text\n  - [ ] a\n").count == 1)
    // quote-relative indentation
    #expect(TaskItem.parseAll(in: "> - [ ] a\n>   - [ ] b\n").map(\.parentIndex) == [nil, 0])
    #expect(TaskItem.edit(in: "    - [ ] c\n", line: 0) { _ in } == nil)
}

@Test func hexColorsAreNotTags() {
    for color in ["#ff0000", "#1f6feb", "#FF00AA80", "#123", "#1234", "#a1b"] {
        let t = task("- [ ] use \(color) here")
        #expect(t.tags.isEmpty, "\(color)")
        #expect(t.text == "use \(color) here")
    }
    #expect(task("- [ ] #face").tags == ["face"])
    #expect(task("- [ ] #fff #abc").tags == ["fff", "abc"])
    #expect(task("- [ ] #facade").tags == ["facade"])
    #expect(task("- [ ] #ff00").tags.isEmpty)
    #expect(task("- [ ] #fffff").tags == ["fffff"])
    #expect(task("- [ ] #bad").tags == ["bad"])
}

@Test func linkLabelsWithBrackets() {
    #expect(task("- [ ] [outer [inner] @2026-12-11 reminder](target)").due == nil)
    #expect(task("- [ ] [label \\] @2026-12-11 reminder](target)").due == nil)
    #expect(task("- [ ] [a `]` @2026-12-11](t)").due == nil)
    #expect(task("- [ ] [a](t\\) @2026-12-11) b").due == nil)
    #expect(task("- [ ] [a](t) @2026-12-11").due == due("2026-12-11"))
    #expect(task("- [ ] [a] @2026-12-11").due == due("2026-12-11"))
    var t = task("- [ ] [outer [inner] @2026-12-11 x](target)")
    t.setDue(due("2026-01-01"))
    #expect(t.source == "- [ ] [outer [inner] @2026-12-11 x](target) @2026-01-01")
}

@Test func escapedTokens() {
    #expect(task("- [ ] a \\@2026-12-11").due == nil)
    #expect(task("- [ ] a \\#tag").tags.isEmpty)
    #expect(task("- [ ] a \\!!").priority == nil)
    #expect(task("- [ ] a \\done:2026-01-01").completedOn == nil)
}

@Test func htmlCommentsAndMathAreProtected() {
    #expect(task("- [ ] a <!-- @2026-12-11 --> b").due == nil)
    #expect(task("- [ ] a $x @2026-12-11 y$ b").due == nil)
    #expect(task("- [ ] costs $5 and $6 @2026-12-11").due == due("2026-12-11"))
    #expect(task("- [ ] a <!-- unclosed @2026-12-11").due == due("2026-12-11"))
}

@Test func calloutsAndQuotesAcrossLines() {
    let note = "> [!todo] Title\n> - [ ] a @2026-12-11\n>   - [x] b\n> text\n> > - [ ] nested quote\n"
    let tasks = TaskItem.parseAll(in: note)
    #expect(tasks.map(\.text) == ["a", "b", "nested quote"])
    #expect(tasks[1].parentIndex == 0)
    #expect(
        TaskItem.edit(in: note, line: 2) { $0.setState(.cancelled) }
            == note.replacingOccurrences(of: "[x] b", with: "[-] b"))
}

@Test func backtickRunsOfDifferentLength() {
    #expect(task("- [ ] ``a ` b`` @2026-12-11").due == due("2026-12-11"))
    #expect(task("- [ ] ``a @2026-12-11 ` b``").due == nil)
    #expect(task("- [ ] ` `` @2026-12-11 `").due == nil)
    #expect(task("- [ ] `a` `b @2026-12-11").due == due("2026-12-11"))
}

@Test func tabsAsSeparators() {
    let t = task("-\t[ ]\tfoo\t@2026-12-11\t!!\t#t")
    #expect(t.due == due("2026-12-11"))
    #expect(t.priority == .medium)
    #expect(t.tags == ["t"])
    #expect(t.text == "foo")
}

// MARK: Review round 3: container blocks

@Test func fenceOpenedAfterListMarker() {
    let note = "- ```\n  - [ ] in code\n  ```\n- [ ] real\n"
    #expect(TaskItem.parseAll(in: note).map(\.text) == ["real"])
    let numbered = "1. ~~~\n   - [ ] in code\n   ~~~\n2. [ ] real\n"
    #expect(TaskItem.parseAll(in: numbered).map(\.text) == ["real"])
}

@Test func fenceEndsWithItsContainer() {
    #expect(TaskItem.parseAll(in: "> ```\n> - [ ] code\n- [ ] after\n").map(\.text) == ["after"])
    #expect(TaskItem.parseAll(in: "> ```\n> - [ ] code\n\n- [ ] after\n").map(\.text) == ["after"])
    #expect(TaskItem.parseAll(in: "> ```\n> - [ ] code\nplain\n- [ ] after\n").map(\.text) == ["after"])
    #expect(TaskItem.parseAll(in: "- a\n  ```\n  - [ ] code\n- [ ] after\n").map(\.text) == ["after"])
    // a blank line does not end a fence in a list item
    #expect(TaskItem.parseAll(in: "- a\n  ```\n\n  - [ ] code\n  ```\n- [ ] after\n").map(\.text) == ["after"])
    #expect(TaskItem.parseAll(in: "> ```\n>\n> - [ ] code\n").isEmpty)
    // a closing fence needs the same character
    #expect(TaskItem.parseAll(in: "```\n~~~\n- [ ] code\n```\n- [ ] after\n").map(\.text) == ["after"])
}

@Test func fenceInListInQuote() {
    let note = "> - [ ] a\n>   ```\n>   - [ ] x\n>   ```\n> - [ ] b\n"
    let tasks = TaskItem.parseAll(in: note)
    #expect(tasks.map(\.text) == ["a", "b"])
    #expect(tasks[0].attachedText.map(\.lineNumber) == [1, 2, 3])
    #expect(tasks[1].parentIndex == nil)
}

@Test func quoteInList() {
    let note = "- [ ] a\n  > - [ ] q\n  > - [ ] r\n- [ ] z\n"
    let tasks = TaskItem.parseAll(in: note)
    #expect(tasks.map(\.text) == ["a", "q", "r", "z"])
    #expect(tasks.map(\.parentIndex) == [nil, 0, 0, nil])
    #expect(tasks[0].subtaskCount == 2)
}

@Test func containerEndings() {
    let note = "- [ ] a\n  - [ ] b\n    - [ ] c\n  - [ ] d\n- [ ] e\n\ntext\n\n  - [ ] f\n"
    let tasks = TaskItem.parseAll(in: note)
    #expect(tasks.map(\.parentIndex) == [nil, 0, 1, 0, nil, nil])
    #expect(tasks.map(\.text) == ["a", "b", "c", "d", "e", "f"])
    let quote = "- [ ] a\n  > - [ ] q\n  plain\n- [ ] z\n"
    #expect(TaskItem.parseAll(in: quote).map(\.parentIndex) == [nil, 0, nil])
    let attached = "- [ ] a\n  continuation\n  - plain\n    deeper\nout\n"
    // `out` is a lazy continuation of the paragraph of `deeper`: it is still in the item.
    #expect(TaskItem.parseAll(in: attached)[0].attachedText.map(\.lineNumber) == [1, 2, 3, 4])
    let ended = "- [ ] a\n  continuation\n  - plain\n    deeper\n\nout\n"
    #expect(TaskItem.parseAll(in: ended)[0].attachedText.map(\.lineNumber) == [1, 2, 3])
}

@Test func commentInsideContainers() {
    let note = "> %%\n> - [ ] hidden\n> %%\n> - [ ] visible\n"
    #expect(TaskItem.parseAll(in: note).map(\.text) == ["visible"])
    let inFence = "```\n%%\n```\n- [ ] a\n"
    #expect(TaskItem.parseAll(in: inFence).map(\.text) == ["a"])
}

@Test func decomposedTags() {
    let t = task("- [ ] x #cafe\u{301} y")
    #expect(t.tags == ["caf\u{e9}"])
    #expect(t.text == "x y")
    #expect(task("- [ ] x #caf\u{e9}").tags == t.tags)
    #expect(task("- [ ] x #e\u{301}a").tags == ["\u{e9}a"])
    #expect(task("- [ ] x @2026-12-11\u{301}").due == nil)
    #expect(task("- [ ] x !\u{301}").priority == nil)
    #expect(task("- [ ] x every week\u{301}").recurrence == nil)
    #expect(task("- [ ] x done:2026-01-01\u{301}").completedOn == nil)
    var u = task("- [ ] x #cafe\u{301}")
    u.setPriority(.low)
    #expect(u.source == "- [ ] x #cafe\u{301} !")
}

// swiftlint:enable identifier_name

// MARK: Containers as in the editor (#172)

@Test func lazyLinesKeepTheContainerOfATask() {
    // The line without a marker continues the paragraph of the quote, so the next task is still in the quote and
    // the subtask is still a subtask.
    let note = "> - [ ] a\nlazy\n>   - [ ] b\n"
    let tasks = TaskItem.parseAll(in: note)
    #expect(tasks.map(\.text) == ["a", "b"])
    #expect(tasks.map(\.parentIndex) == [nil, 0])
    #expect(tasks[0].attachedText.map(\.lineNumber) == [1])
    // A line that starts a block is not lazy: the list item, the quote, a heading end the one before.
    let blocks = TaskItem.parseAll(in: "> - [ ] a\n- [ ] b\n> - [ ] c\n# H\n- [ ] d\n")
    #expect(blocks.map(\.parentIndex) == [nil, nil, nil, nil])
    #expect(blocks.map(\.text) == ["a", "b", "c", "d"])
    // After a blank line or a heading there is no paragraph to continue.
    #expect(TaskItem.parseAll(in: "- [ ] a\n\nb\n")[0].attachedText.isEmpty)
    #expect(TaskItem.parseAll(in: "> # - [ ] a\nb\n").isEmpty)
}

@Test func parenthesisListsAndNumbers() {
    let tasks = TaskItem.parseAll(in: "1) [ ] a\n2) [x] b\n   1) [ ] c\n")
    #expect(tasks.map(\.text) == ["a", "b", "c"])
    #expect(tasks.map(\.parentIndex) == [nil, nil, 1])
    // An ordered item that does not start with 1 cannot interrupt a paragraph, so it is no task.
    #expect(TaskItem.parseAll(in: "text\n2. [ ] a\n").isEmpty)
    #expect(TaskItem.parseAll(in: "text\n1. [ ] a\n").count == 1)
    #expect(TaskItem.parseAll(in: "text\n\n2. [ ] a\n").count == 1)
    #expect(TaskItem.parseAll(in: "- a\n2. [ ] b\n").count == 1)
}

@Test func itemContentIsRelativeToTheContainerAroundIt() {
    // The quote markers of the second line are narrower than those of the first: the item still continues.
    let note = "   > > 1.  one\n>>\n>>     - [ ] two\n"
    #expect(TaskItem.parseAll(in: note).map(\.text) == ["two"])
    let indented = "   > > 1.  one\n>>\n>>         - [ ] code\n"
    #expect(TaskItem.parseAll(in: indented).isEmpty)
}

@Test func blocksThatEndAParagraphEndItForLazyLinesAndNumbers() {
    // A thematic break and a setext underline are not paragraph text: a numbered item may start a list after them.
    #expect(TaskItem.parseAll(in: "Text\n\n***\n2. [ ] a\n").count == 1)
    #expect(TaskItem.parseAll(in: "Nadpis\n=====\n2. [ ] a\n").count == 1)
    #expect(TaskItem.parseAll(in: "x\n\n---\n3. [ ] a\n").count == 1)
    #expect(TaskItem.parseAll(in: "x\n2. [ ] a\n").isEmpty)
    // Nor can a line without indentation continue them lazily: it ends the item.
    #expect(TaskItem.parseAll(in: "- [ ] a\n  ***\nx\n    - [ ] b\n").count == 1)
    #expect(TaskItem.parseAll(in: "- [ ] a\n  ***\nx\n  - [ ] b\n").map(\.parentIndex) == [nil, nil])
}

@Test func tablesAreNotContinuedLazily() {
    let table = "- [ ] a\n  | h | i |\n  | - | - |\nx\n"
    #expect(TaskItem.parseAll(in: table + "    - [ ] b\n").count == 1)
    #expect(TaskItem.parseAll(in: table + "  - [ ] b\n").map(\.parentIndex) == [nil, nil])
    // Without a delimiter row the line is text of the item and the line after it a subtask.
    let text = "- [ ] a\n  | h | i |\nx\n  - [ ] b\n"
    #expect(TaskItem.parseAll(in: text).map(\.parentIndex) == [nil, 0])
    // A lazy delimiter row makes no table.
    #expect(TaskItem.parseAll(in: "> a | b\n| - | - |\n- [ ] c\n").count == 1)
}

// MARK: Frontmatter (#284)

@Test func tasksInFrontmatterAreNoTasksAndLineNumbersStay() {
    let note = "---\ntemplate: |\n  - [ ] daily review\ntitle: x\n---\n- [ ] a\n  text\n  - [ ] b\n"
    let tasks = TaskItem.parseAll(in: note)
    #expect(tasks.map(\.text) == ["a", "b"])
    #expect(tasks.map(\.lineNumber) == [5, 7])
    #expect(tasks[1].parentIndex == 0)
    #expect(tasks[0].attachedText.map(\.lineNumber) == [6])
}

@Test func editWritesToTheLineOfTheTaskBehindFrontmatter() throws {
    let note = "---\ntemplate: |\n  - [ ] daily review\n...\r\n- [ ] a\r\n- [ ] b\r\n"
    let line = try #require(TaskItem.parseAll(in: note).last?.lineNumber)
    let edited = TaskItem.edit(in: note, line: line) { $0.setState(.done, completedOn: nil) }
    #expect(edited == "---\ntemplate: |\n  - [ ] daily review\n...\r\n- [ ] a\r\n- [x] b\r\n")
    // The line of the YAML is not a task.
    #expect(TaskItem.edit(in: note, line: 2) { $0.setState(.done, completedOn: nil) } == nil)
}

@Test func unclosedAndMisplacedFrontmatterIsPlainText() {
    #expect(TaskItem.parseAll(in: "---\n- [ ] a\n").map(\.lineNumber) == [1])
    #expect(TaskItem.parseAll(in: "\n---\n- [ ] a\n---\n- [ ] b\n").map(\.lineNumber) == [2, 4])
    #expect(TaskItem.parseAll(in: "\u{FEFF}---\n- [ ] a\n---\n- [ ] b\n").map(\.lineNumber) == [3])
    #expect(TaskItem.parseAll(in: "---\n---\n- [ ] a\n").map(\.lineNumber) == [2])
}

@Test func commentMarkerInTheBracesOfACalloutOpensNoComment() {
    // the braces of the callout marker are no text (MarkdownKit and the preview agree): the task stays
    let note = "> [!tip]{.red %%}\n> - [ ] Visible\n> %%\n"
    #expect(TaskItem.parseAll(in: note).map(\.text) == ["Visible"])
    #expect(TaskItem.parseAll(in: "> > [!tip]{%%}- T\n> > - [ ] Nested\n").map(\.text) == ["Nested"])
    #expect(TaskItem.parseAll(in: "- > [!tip]{.red %%}\n  > - [ ] In item\n").map(\.text) == ["In item"])
    // a real comment after the marker (in the title) and `%%` in a plain quote still work
    #expect(
        TaskItem.parseAll(in: "> [!tip]{.red} T %%\n> - [ ] hidden\n> %%\n> - [ ] shown\n").map(\.text) == ["shown"])
    #expect(TaskItem.parseAll(in: "> text %%\n> - [ ] hidden\n> %%\n> - [ ] shown\n").map(\.text) == ["shown"])
    // only the line that opens the callout: on the line of a quote that goes on, `%%` in braces is a comment
    #expect(
        TaskItem.parseAll(in: "> text\n> [!tip]{.red %%}\n> - [ ] hidden\n> %%\n> - [ ] shown\n").map(\.text) == [
            "shown"
        ])
    // a backtick in the braces pairs with none in the title
    #expect(
        TaskItem.parseAll(in: "> [!tip]{`} %% hidden`\n> - [ ] hidden\n> %%\n> - [ ] shown\n").map(\.text) == ["shown"])
    // not a callout marker (no space behind it): the `%%` is a comment as before
    #expect(TaskItem.parseAll(in: "> [!tip]{.red %%}x\n> - [ ] hidden\n> %%\n").isEmpty)
}
