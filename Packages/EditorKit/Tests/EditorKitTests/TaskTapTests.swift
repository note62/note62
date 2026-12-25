import Foundation
import MarkdownKit
import Testing

@testable import EditorKit

@Suite struct TaskTapTests {
    private func box(
        _ text: String, on line: String, isEditable: Bool = true, isPlainText: Bool = false
    ) -> Int? {
        let nsText = text as NSString
        let location = nsText.range(of: line).location
        let syntax = SyntaxModel(text)
        return TaskTap.checkbox(
            in: nsText, at: location, isEditable: isEditable, isPlainText: isPlainText,
            tokens: { syntax.tokens(in: $0) })
    }

    @Test(arguments: [
        "- [ ] a", "* [x] a", "1. [@] a", "  - [-] a", "> - [~] a", "> [!note]\n> - [ ] a",
    ])
    func aTaskIsHit(text: String) throws {
        let line = try #require(text.components(separatedBy: "\n").last)
        #expect(box(text, on: line) == (text as NSString).range(of: "[", options: .backwards).location)
    }

    @Test(arguments: [
        "```\n- [ ] a\n```", "---\nk: v\n- [ ] a\n---\n", "%%\n- [ ] a\n%%", "<!--\n- [ ] a\n-->",
        "text\n\n    - [ ] a", "- a", "[ ] a", "a - [ ] a",
    ])
    func nothingElseIsHit(text: String) {
        #expect(box(text, on: text.contains("- [ ] a") ? "- [ ] a" : "a") == nil)
    }

    @Test func readOnlyAndPlainTextDoNothing() {
        #expect(box("- [ ] a", on: "- [ ] a", isEditable: false) == nil)
        #expect(box("- [ ] a", on: "- [ ] a", isPlainText: true) == nil)
    }

    @Test func targetEndsWhereTheTextStartsAndIsWideEnough() {
        let checkbox = CGRect(x: 30, y: 10, width: 20, height: 24)
        let target = TaskTap.target(checkbox: checkbox, textStartX: 55)
        #expect(target == CGRect(x: 11, y: 10, width: 44, height: 24))
        // A deeply indented checkbox: the target starts no later than the checkbox itself.
        let wide = TaskTap.target(checkbox: CGRect(x: 100, y: 0, width: 60, height: 20), textStartX: 170)
        #expect(wide == CGRect(x: 100, y: 0, width: 70, height: 20))
    }

    @Test func targetIsMirroredOnARightToLeftLine() {
        let checkbox = CGRect(x: 300, y: 0, width: 20, height: 24)
        let target = TaskTap.target(checkbox: checkbox, textStartX: 295)
        #expect(target == CGRect(x: 295, y: 0, width: 44, height: 24))
    }

    @Test func textStartIsBehindTheCheckboxAndItsSpaces() {
        #expect(TaskTap.textStart(in: "x\n- [ ]  abc", box: 4) == 9)
    }

    private func tap(_ text: String, selection: NSRange, box: Int) throws -> (text: String, selection: NSRange) {
        let nsText = text as NSString
        let edit = try #require(
            TaskTap.edit(box: box, in: nsText, selection: selection) {
                EditorCommands.edit(
                    .toggleTask, in: nsText, selection: $0,
                    context: EditorContext(lineKind: .plain, today: "2026-01-02"))
            })
        return (edit.applying(to: text), edit.selection)
    }

    @Test func theCaretElsewhereStaysAtItsPlace() throws {
        let text = "- [ ] a\n- [ ] b\nend"
        let caret = (text as NSString).range(of: "end").location + 2
        let result = try tap(text, selection: NSRange(location: caret, length: 0), box: 2)
        #expect(result.text == "- [x] a done:2026-01-02\n- [ ] b\nend")
        #expect((result.text as NSString).substring(from: result.selection.location) == "d")
    }

    @Test func theCaretOnTheTaskStaysInItsText() throws {
        let result = try tap("- [ ] abc", selection: NSRange(location: 7, length: 0), box: 2)
        #expect(result.text == "- [x] abc done:2026-01-02")
        #expect(result.selection == NSRange(location: 7, length: 0))
    }

    @Test func aRecurringTaskGetsItsNextOccurrenceAndTheCaretBelowStays() throws {
        let text = "- [ ] a every day @2026-01-02\nend"
        let caret = (text as NSString).length
        let result = try tap(text, selection: NSRange(location: caret, length: 0), box: 2)
        #expect(result.text.components(separatedBy: "\n").count == 3)
        #expect(result.selection.location == (result.text as NSString).length)
    }

    @Test func aSelectionOnARecurringTaskStays() throws {
        let text = "- [ ] abc every day @2026-01-02\nend"
        let done = try tap(text, selection: NSRange(location: 6, length: 3), box: 2)
        #expect((done.text as NSString).substring(with: done.selection) == "abc")
        #expect((done.text as NSString).lineRange(for: done.selection).location > 0)
        // Reopening removes the occurrence above again, and the selection follows the task back.
        let box = (done.text as NSString).range(of: "[x]").location
        let reopened = try tap(done.text, selection: done.selection, box: box)
        #expect(reopened.text == text)
        #expect(reopened.selection == NSRange(location: 6, length: 3))
    }

    @Test(arguments: ["^id", "abc", "id"])
    func aSelectionKeepsItsTextWhenDoneComesAndGoes(selected: String) throws {
        let open = "- [ ] abc ^id"
        let done = try tap(open, selection: (open as NSString).range(of: selected), box: 2)
        #expect(done.text == "- [x] abc done:2026-01-02 ^id")
        #expect((done.text as NSString).substring(with: done.selection) == selected)
        let reopened = try tap(done.text, selection: done.selection, box: 2)
        #expect(reopened.text == open)
        #expect((reopened.text as NSString).substring(with: reopened.selection) == selected)
    }

    @Test func aCaretAtTheEndStaysBeforeDone() throws {
        let result = try tap("- [ ] abc", selection: NSRange(location: 9, length: 0), box: 2)
        #expect(result.selection == NSRange(location: 9, length: 0))
    }
}
