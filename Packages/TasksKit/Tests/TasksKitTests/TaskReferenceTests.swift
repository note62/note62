import Foundation
import Testing

@testable import TasksKit

/// A date or a tag inside a reference link is link text, as inside `[text](url)`; the label must be defined
/// somewhere in the note (the editor reads it the same way, see `TaskParityTests` in IndexKit).
@Suite struct TaskReferenceTests {
    private func first(_ note: String) -> TaskItem { TaskItem.parseAll(in: note)[0] }

    @Test func fullReferenceKeepsDateInLinkText() {
        let task = first("- [ ] Read [meeting @2026-12-24 notes][ref]\n\n[ref]: /url\n")
        #expect(task.due == nil)
        #expect(task.text == "Read [meeting @2026-12-24 notes][ref]")
    }

    @Test func undefinedLabelIsPlainText() {
        let task = first("- [ ] Read [meeting @2026-12-24 notes][ref]\n")
        #expect(task.due != nil)
    }

    @Test func collapsedAndShortcutForms() {
        #expect(first("- [ ] [due @2026-12-24 y][]\n\n[due @2026-12-24 y]: /u\n").due == nil)
        #expect(first("- [ ] see [due @2026-12-24 y]\n\n[Due @2026-12-24 y]: /u\n").due == nil)
    }

    @Test func imageFormAndDefinitionBeforeUse() {
        #expect(first("[img]: /a.png\n\n- [ ] ![at @2026-12-24 y][img]\n").due == nil)
    }

    @Test func definitionLabelIsCaseAndSpaceInsensitive() {
        #expect(first("- [ ] [x @2026-12-24 y][My   Ref]\n\n[my ref]: /u \"title\"\n").due == nil)
    }

    @Test func linksCannotContainLinks() {
        // The outer brackets are text when the text has a link; the date is outside any link then.
        let task = first("- [ ] [a [b][r] @2026-12-24 y][r]\n\n[r]: /u\n")
        #expect(task.due != nil)
    }

    @Test func notALinkDefinition() {
        // Footnote, wikilink target, a task state in a list item and a definition after a paragraph line.
        #expect(first("- [ ] [x @2026-12-24 y][^a]\n\n[^a]: /u\n").due != nil)
        #expect(first("- [ ] [x @2026-12-24 y][a]\n\n[a]: [[Note]]\n").due != nil)
        #expect(first("- [ ] [x @2026-12-24 y][x]\n\n- [x]: done\n").due != nil)
        #expect(first("- [ ] [x @2026-12-24 y][a]\n\ntext\n[a]: /u\n").due != nil)
    }

    @Test func definitionInsideACodeBlockDefinesNothing() {
        #expect(first("- [ ] [x @2026-12-24 y][a]\n\n```\n[a]: /u\n```\n").due != nil)
    }

    @Test func setDueKeepsTheLinkText() {
        let note = "- [ ] Read [meeting @2026-12-24 notes][ref]\n\n[ref]: /url\n"
        let date = TaskDate(year: 2027, month: 1, day: 5)!
        let edited = TaskItem.edit(in: note, line: 0) { $0.setDue(TaskDue(date: date)) }
        #expect(edited?.hasPrefix("- [ ] Read [meeting @2026-12-24 notes][ref] @2027-01-05") == true)
    }

    @Test func editsKeepReadingTheLineWithTheLabelsOfTheNote() {
        var task = first("- [ ] Read [a @2026-12-24 y][ref] #t\n\n[ref]: /url\n")
        task.setPriority(.high)
        #expect(task.due == nil)
        #expect(task.priority == .high)
    }

    @Test func definitionOverLinesDefinesTheLabel() {
        // The destination on the line after `[ref]:`, and a title after it, make a definition.
        #expect(first("- [ ] [x @2026-12-24 y][ref]\n\n[ref]:\n/url\n").due == nil)
        #expect(first("- [ ] [x @2026-12-24 y][ref]\n\n[ref]:\n  /url\n  'title'\n").due == nil)
        #expect(first("- [ ] [x @2026-12-24 y][ref]\n\n[ref]: /url\n(title)\n").due == nil)
        // Nothing, a blank line or a block of its own after `[ref]:` does not.
        #expect(first("- [ ] [x @2026-12-24 y][ref]\n\n[ref]:\n\n/url\n").due != nil)
        #expect(first("- [ ] [x @2026-12-24 y][ref]\n\n[ref]:\n> /url\n").due != nil)
        #expect(first("- [ ] [x @2026-12-24 y][ref]\n\n[ref]:\n/url %% c\n").due != nil)
    }
}
