import Foundation
import TasksKit
import Testing

@testable import EditorKit

// 2026-12-11 is a Friday.
private let today = TaskDate(year: 2026, month: 12, day: 11)!
private let editable = DateSheetRequest.Editor(isEditable: true, isPlainText: false, isComposing: false)

/// The text and the caret at `‸`.
private func split(_ marked: String) -> (NSString, Int) {
    let caret = (marked as NSString).range(of: "‸").location
    return (marked.replacingOccurrences(of: "‸", with: "") as NSString, caret)
}

private func applied(_ edit: TextEdit, to text: NSString) -> String {
    text.replacingCharacters(in: edit.range, with: edit.replacement)
}

private func value(_ day: Int, recurrence: String? = nil) -> DatePickerValue {
    DatePickerValue(
        date: TaskDate(year: 2026, month: 12, day: day)!,
        recurrence: recurrence.flatMap { TaskItem.parse(line: "- [ ] a " + $0)?.recurrence })
}

/// The bridge of the date sheet of the iOS editor: when the "Pick Date" suggestion and a tap open the sheet, and
/// that its value is written only into the line it was opened for.
@Suite struct DateSheetRequestTests {
    @Test func aTypedAtSignOffersPickDateAndTheValueReplacesIt() throws {
        let (text, caret) = split("- [ ] call @zítra‸")
        let request = try #require(
            DateSheetRequest.typed(
                in: text, selection: NSRange(location: caret, length: 0), editor: editable, lineKind: .plain))
        #expect(request.context.origin == .typing)
        #expect(request.startValue(today: today).date == TaskDate(year: 2026, month: 12, day: 12))
        let edit = try #require(request.edit(applying: value(24), in: text, today: today))
        #expect(applied(edit, to: text) == "- [ ] call @2026-12-24")
    }

    @Test func noSuggestionWhereNoDateCanBePicked() {
        let (text, caret) = split("- [ ] call @‸")
        let at = NSRange(location: caret, length: 0)
        let editors = [
            DateSheetRequest.Editor(isEditable: false, isPlainText: false, isComposing: false),
            DateSheetRequest.Editor(isEditable: true, isPlainText: true, isComposing: false),
            DateSheetRequest.Editor(isEditable: true, isPlainText: false, isComposing: true),
        ]
        for editor in editors {
            #expect(DateSheetRequest.typed(in: text, selection: at, editor: editor, lineKind: .plain) == nil)
        }
        for kind in [LineKind.code, .frontmatter, .table] {
            #expect(DateSheetRequest.typed(in: text, selection: at, editor: editable, lineKind: kind) == nil)
        }
        let selected = NSRange(location: caret - 1, length: 1)
        #expect(DateSheetRequest.typed(in: text, selection: selected, editor: editable, lineKind: .plain) == nil)
        let (plain, end) = split("- [ ] call‸")
        #expect(
            DateSheetRequest.typed(
                in: plain, selection: NSRange(location: end, length: 0), editor: editable, lineKind: .plain) == nil)
    }

    @Test func aTapOnADateOpensItsValueAndTheEditReplacesIt() throws {
        let (text, caret) = split("- [ ] pay @2026-12-‸20 #bills")
        let request = try #require(DateSheetRequest.tapped(in: text, at: caret, editor: editable, lineKind: .plain))
        #expect(request.context.origin == .existing)
        #expect(request.startValue(today: today).date == TaskDate(year: 2026, month: 12, day: 20))
        let edit = try #require(request.edit(applying: value(22), in: text, today: today))
        #expect(applied(edit, to: text) == "- [ ] pay @2026-12-22 #bills")
        // The caret goes behind the new date, not back into it where it was tapped.
        #expect(edit.selection == NSRange(location: 21, length: 0))
    }

    @Test func aTapOnARecurrenceOpensIt() throws {
        let (text, caret) = split("- [ ] pay @2026-12-20 every 2 w‸eeks")
        let request = try #require(DateSheetRequest.tapped(in: text, at: caret, editor: editable, lineKind: .plain))
        #expect(request.context.origin == .recurrence)
        let edit = try #require(request.edit(applying: value(20, recurrence: "every month"), in: text, today: today))
        #expect(applied(edit, to: text) == "- [ ] pay @2026-12-20 every month")
        #expect(edit.selection == NSRange(location: 33, length: 0))
    }

    @Test func aTapDoesNotOpenATypedAtSignNorWhereNoDateCanBePicked() {
        let (typed, end) = split("- [ ] call @zít‸")
        #expect(DateSheetRequest.tapped(in: typed, at: end, editor: editable, lineKind: .plain) == nil)
        let (text, caret) = split("- [ ] pay @2026-12-‸20")
        let readOnly = DateSheetRequest.Editor(isEditable: false, isPlainText: false, isComposing: false)
        #expect(DateSheetRequest.tapped(in: text, at: caret, editor: readOnly, lineKind: .plain) == nil)
        #expect(DateSheetRequest.tapped(in: text, at: caret, editor: editable, lineKind: .code) == nil)
    }

    /// A sync changed the date, the recurrence or the text of the line while the sheet was open: the values the
    /// sheet showed must not overwrite it.
    @Test func aLineChangedWhileTheSheetWasOpenIsNotOverwritten() throws {
        let (text, caret) = split("- [ ] pay @2026-12-‸20 every week")
        let request = try #require(DateSheetRequest.tapped(in: text, at: caret, editor: editable, lineKind: .plain))
        let changed: [NSString] = [
            "- [ ] pay @2026-12-21 every week", "- [ ] pay @2026-12-20 every month", "- [ ] pay rent @2026-12-20",
            "- [x] pay @2026-12-20 every week", "",
        ]
        for now in changed {
            #expect(request.edit(applying: value(24), in: now, today: today) == nil, "\(now)")
        }
        // Another line changing leaves the date where it was: the edit still goes in.
        let other = ("- [ ] pay @2026-12-20 every week\n- [ ] more") as NSString
        #expect(request.edit(applying: value(24), in: other, today: today) != nil)
    }
}
