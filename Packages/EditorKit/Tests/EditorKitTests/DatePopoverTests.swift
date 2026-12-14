#if canImport(AppKit)
import AppKit
import Foundation
import TasksKit
import Testing

@testable import EditorKit

@MainActor private var openWindows: [NSWindow] = []

@MainActor
private func makeController(_ text: String) -> (EditorController, EditorSession) {
    let session = EditorSession(text: text, clock: ManualClock())
    let controller = EditorController(session: session, configuration: EditorConfiguration(), appearance: .light)
    controller.textView.setSelectedRange(NSRange(location: (text as NSString).length, length: 0))
    // The undo manager is the one of the window.
    let window = NSWindow(
        contentRect: NSRect(x: 0, y: 0, width: 600, height: 400), styleMask: [.titled], backing: .buffered,
        defer: true)
    window.isReleasedWhenClosed = false
    window.contentView = controller.scrollView
    openWindows.append(window)
    // No run loop here: the steps of undo are cut by hand, like the events of the user cut them.
    controller.textView.undoManager?.groupsByEvent = false
    controller.textView.undoManager?.beginUndoGrouping()
    return (controller, session)
}

@MainActor
private func type(_ controller: EditorController, _ text: String) async {
    controller.textView.insertText(text, replacementRange: controller.textView.selectedRange())
    // the check of the caret runs after the edit has settled
    for _ in 0..<3 { await Task.yield() }
}

/// Ends the step of undo the typing made, so that what follows is one step of its own.
@MainActor
private func newUndoStep(_ controller: EditorController) {
    controller.textView.undoManager?.endUndoGrouping()
    controller.textView.undoManager?.beginUndoGrouping()
}

@MainActor
private func undo(_ controller: EditorController) {
    controller.textView.undoManager?.endUndoGrouping()
    controller.textView.undoManager?.undo()
    controller.textView.undoManager?.beginUndoGrouping()
}

@MainActor @Suite struct DatePopoverTests {
    private let today = TaskDate(EditorContext.todayText())!

    @Test func atSignOpensThePopoverAndEscapeClosesIt() async {
        let (controller, _) = makeController("- [ ] call ")
        await type(controller, "@")
        #expect(controller.datePopup != nil)
        #expect(controller.textView(controller.textView, doCommandBy: #selector(NSResponder.cancelOperation(_:))))
        #expect(controller.datePopup == nil)
        #expect(controller.textView.string == "- [ ] call @")
    }

    @Test func wordThatIsNotADateClosesIt() async {
        let (controller, _) = makeController("- [ ] call ")
        await type(controller, "@")
        await type(controller, "x")
        #expect(controller.datePopup == nil)
    }

    @Test func arrowsMoveTheDayAndReturnInsertsItAsOneUndoStep() async throws {
        let (controller, session) = makeController("- [ ] call ")
        await type(controller, "@")
        let model = try #require(controller.datePopup?.model)
        #expect(model.value.date == today)
        _ = controller.textView(controller.textView, doCommandBy: #selector(NSResponder.moveRight(_:)))
        _ = controller.textView(controller.textView, doCommandBy: #selector(NSResponder.moveDown(_:)))
        let expected = try #require(today.adding(days: 8))
        #expect(model.value.date == expected)
        newUndoStep(controller)
        #expect(controller.textView(controller.textView, doCommandBy: #selector(NSResponder.insertNewline(_:))))
        #expect(controller.textView.string == "- [ ] call @\(expected)")
        #expect(controller.datePopup == nil)
        #expect(controller.textView.selectedRange().location == (controller.textView.string as NSString).length)
        #expect(session.isDirty)
        // one undo takes the whole date back to the typed `@`
        undo(controller)
        #expect(controller.textView.string == "- [ ] call @")
    }

    @Test func typedWordMovesTheDateAndIsReplaced() async throws {
        let (controller, _) = makeController("- [ ] call ")
        await type(controller, "@zítra")
        let model = try #require(controller.datePopup?.model)
        let tomorrow = try #require(today.adding(days: 1))
        #expect(model.value.date == tomorrow)
        _ = controller.textView(controller.textView, doCommandBy: #selector(NSResponder.insertNewline(_:)))
        #expect(controller.textView.string == "- [ ] call @\(tomorrow)")
    }

    @Test func quickChoiceInsertsWithTimeAndRecurrence() async throws {
        let (controller, _) = makeController("- [ ] call ")
        await type(controller, "@")
        let model = try #require(controller.datePopup?.model)
        model.timeText = "9:30"
        model.value.recurrence = .interval(count: 1, unit: .week)
        model.choose(.tomorrow)
        let tomorrow = try #require(today.adding(days: 1))
        #expect(controller.textView.string == "- [ ] call @\(tomorrow) 09:30 every week")
    }

    @Test func invalidTimeBlocksTheInsertion() async throws {
        let (controller, _) = makeController("- [ ] call ")
        await type(controller, "@")
        let model = try #require(controller.datePopup?.model)
        model.timeText = "99:99"
        model.accept()
        #expect(controller.textView.string == "- [ ] call @")
        #expect(controller.datePopup != nil)
    }

    @Test func quickChoiceOfADayDoesNotSwallowAnInvalidTime() async throws {
        let (controller, _) = makeController("- [ ] call ")
        await type(controller, "@")
        let model = try #require(controller.datePopup?.model)
        model.timeText = "25:00"
        model.choose(.tomorrow)
        // Nothing is inserted and the field keeps what the user typed.
        #expect(controller.textView.string == "- [ ] call @")
        #expect(model.timeText == "25:00")
        #expect(model.focusTime)
        #expect(controller.datePopup != nil)
    }

    @Test func clickOnADateOpensItWithItsValueAndRewritesIt() throws {
        let text = "- [ ] call @2026-12-11 09:30 every week"
        let (controller, _) = makeController(text)
        controller.textView.setSelectedRange(NSRange(location: 15, length: 0))
        controller.showDatePopup(forClickAt: 15)
        let model = try #require(controller.datePopup?.model)
        #expect(model.value.date == TaskDate(year: 2026, month: 12, day: 11))
        #expect(model.typedTime == TaskTime(hour: 9, minute: 30))
        #expect(model.value.recurrence == .interval(count: 1, unit: .week))
        model.choose(.noTime)
        newUndoStep(controller)
        model.accept()
        #expect(controller.textView.string == "- [ ] call @2026-12-11 every week")
        undo(controller)
        #expect(controller.textView.string == text)
    }

    @Test func clickOutsideADateOpensNothing() {
        let (controller, _) = makeController("- [ ] call @2026-12-11 later")
        controller.showDatePopup(forClickAt: 5)
        #expect(controller.datePopup == nil)
    }

    @Test func recurrenceSuggestionsAreAcceptedWithReturnAndUndoneInOneStep() async throws {
        let (controller, session) = makeController("- [ ] water every ")
        await type(controller, "we")
        let list = try #require(controller.popup)
        #expect(list.model.suggestions.map(\.insertText) == ["week", "wed"])
        newUndoStep(controller)
        #expect(controller.textView(controller.textView, doCommandBy: #selector(NSResponder.insertNewline(_:))))
        #expect(controller.textView.string == "- [ ] water every week")
        #expect(controller.popup == nil)
        #expect(session.isDirty)
        undo(controller)
        #expect(controller.textView.string == "- [ ] water every we")
    }

    @Test func tagSuggestionsComeFromTheProviderAndKeysSelect() async throws {
        let (controller, session) = makeController("note ")
        session.tagProvider = {
            [EditorTag(name: "projekty/note62", count: 3), EditorTag(name: "projekty/dum", count: 5)]
        }
        await type(controller, "#proj")
        let list = try #require(controller.popup)
        #expect(list.model.suggestions.map(\.insertText) == ["projekty", "projekty/dum", "projekty/note62"])
        _ = controller.textView(controller.textView, doCommandBy: #selector(NSResponder.moveDown(_:)))
        _ = controller.textView(controller.textView, doCommandBy: #selector(NSResponder.insertNewline(_:)))
        #expect(controller.textView.string == "note #projekty/dum")
    }

    @Test func aFullyTypedTagLeavesReturnAlone() async {
        let (controller, session) = makeController("note ")
        session.tagProvider = { [EditorTag(name: "kolo", count: 1)] }
        await type(controller, "#kolo")
        #expect(controller.popup == nil)
        #expect(!controller.textView(controller.textView, doCommandBy: #selector(NSResponder.insertNewline(_:))))
    }
}
#endif
