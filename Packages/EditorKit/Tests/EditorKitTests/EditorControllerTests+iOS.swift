#if canImport(UIKit) && !canImport(AppKit)
import Foundation
import Testing
import ThemeKit
import UIKit

@testable import EditorKit

@MainActor
private func makeController(_ text: String, selection: NSRange? = nil) -> (EditorController, EditorSession) {
    let session = EditorSession(text: text, clock: ManualClock())
    let controller = EditorController(session: session, configuration: EditorConfiguration(), appearance: .light)
    controller.textView.selectedRange = selection ?? NSRange(location: (text as NSString).length, length: 0)
    return (controller, session)
}

@MainActor @Suite struct EditorControllerIOSTests {
    @Test func showsTheTextOfTheSession() {
        let (controller, session) = makeController("# Title\n")
        #expect(controller.textView.text == "# Title\n")
        #expect(!session.isDirty)
    }

    @Test func enterContinuesAList() {
        let (controller, session) = makeController("- a")
        let allowed = controller.textView(
            controller.textView, shouldChangeTextIn: NSRange(location: 3, length: 0), replacementText: "\n")
        #expect(!allowed)
        #expect(controller.textView.text == "- a\n- ")
        #expect(controller.textView.selectedRange == NSRange(location: 6, length: 0))
        #expect(session.isDirty)
    }

    @Test func enterInAParagraphIsLeftToUIKit() {
        let (controller, _) = makeController("text")
        #expect(
            controller.textView(
                controller.textView, shouldChangeTextIn: NSRange(location: 4, length: 0), replacementText: "\n"))
    }

    @Test func typingABracketCompletesIt() {
        let (controller, _) = makeController("a ")
        let allowed = controller.textView(
            controller.textView, shouldChangeTextIn: NSRange(location: 2, length: 0), replacementText: "(")
        #expect(!allowed)
        #expect(controller.textView.text == "a ()")
        #expect(controller.textView.selectedRange == NSRange(location: 3, length: 0))
    }

    @Test func backspaceRemovesAnEmptyPair() {
        let (controller, _) = makeController("a ()", selection: NSRange(location: 3, length: 0))
        let allowed = controller.textView(
            controller.textView, shouldChangeTextIn: NSRange(location: 2, length: 1), replacementText: "")
        #expect(!allowed)
        #expect(controller.textView.text == "a ")
    }

    @Test func aKeyThatOnlyMovesTheSelectionIsNotAnEdit() {
        let (controller, session) = makeController("(a)", selection: NSRange(location: 2, length: 0))
        let allowed = controller.textView(
            controller.textView, shouldChangeTextIn: NSRange(location: 2, length: 0), replacementText: ")")
        #expect(!allowed)
        #expect(controller.textView.selectedRange == NSRange(location: 3, length: 0))
        #expect(!session.isDirty)
    }

    @Test func deletingASelectedBracketIsNotABackspaceOfAPair() {
        let (controller, session) = makeController("a()", selection: NSRange(location: 2, length: 1))
        let allowed = controller.textView(
            controller.textView, shouldChangeTextIn: NSRange(location: 2, length: 1), replacementText: "")
        #expect(allowed)
        #expect(controller.textView.text == "a()")
        #expect(!session.isDirty)
    }

    @Test func anotherSessionForTheSameViewTakesOver() {
        let (controller, first) = makeController("one")
        let second = EditorSession(text: "two", clock: ManualClock())
        controller.use(second)
        #expect(controller.textView.text == "two")
        let again = StringBuffer()
        first.attach(again)
        #expect(again.text == "one")
    }

    @Test func shortcutsWrapTheSelection() {
        let (controller, _) = makeController("word", selection: NSRange(location: 0, length: 4))
        #expect(controller.textView.shortcutHandler?(KeyChord("b", .command)) == true)
        #expect(controller.textView.text == "**word**")
    }

    @Test func theHardwareShortcutsAreRegistered() {
        let (controller, _) = makeController("word")
        let inputs = Set((controller.textView.keyCommands ?? []).compactMap(\.input))
        #expect(inputs.contains("b"))
        #expect(inputs.contains("\t"))
        #expect(inputs.contains(UIKeyCommand.inputUpArrow))
    }

    @Test func aChangeFromDiskIsMergedAndKeepsTheCaret() {
        let (controller, session) = makeController("one\ntwo\nthree", selection: NSRange(location: 12, length: 0))
        _ = session.externalChange("one\n2\nthree")
        #expect(controller.textView.text == "one\n2\nthree")
        #expect(controller.textView.selectedRange == NSRange(location: 10, length: 0))
        #expect(!session.isDirty)
    }
}
#endif
