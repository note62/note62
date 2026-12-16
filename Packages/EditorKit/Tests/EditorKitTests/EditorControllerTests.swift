#if canImport(AppKit)
import AppKit
import Foundation
import Testing
import ThemeKit

@testable import EditorKit

// swiftlint:disable large_tuple
@MainActor
private func makeController(
    _ text: String, selection: NSRange? = nil, configuration: EditorConfiguration = EditorConfiguration()
) -> (EditorController, EditorSession, Recorder, ManualClock) {
    let clock = ManualClock()
    let session = EditorSession(text: text, clock: clock)
    let recorder = Recorder()
    session.onEvent = { recorder.events.append($0) }
    let controller = EditorController(session: session, configuration: configuration, appearance: .light)
    controller.textView.setSelectedRange(selection ?? NSRange(location: (text as NSString).length, length: 0))
    return (controller, session, recorder, clock)
}
// swiftlint:enable large_tuple

@MainActor @Suite struct EditorControllerTests {
    @Test func showsTheTextOfTheSession() {
        let (controller, session, _, _) = makeController("# Title\n")
        #expect(controller.textView.string == "# Title\n")
        #expect(!session.isDirty)
        #expect(controller.textView.isRichText == false)
    }

    @Test func aTaskChangesInAnEditorThatIsOnlyCovered() {
        var hidden = EditorConfiguration(isEditable: false)
        hidden.isHidden = true
        let (controller, session, _, _) = makeController("- [ ] a\n", configuration: hidden)
        controller.update(configuration: hidden, appearance: .light)
        #expect(!controller.textView.isEditable)
        // No run loop here: the steps of undo are cut by hand.
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 600, height: 400), styleMask: [.titled], backing: .buffered,
            defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = controller.scrollView
        defer { window.contentView = nil }
        let manager = controller.textView.undoManager!
        manager.groupsByEvent = false
        manager.beginUndoGrouping()
        #expect(session.toggleTask(atLine: 0))
        #expect(controller.textView.string.hasPrefix("- [x] a"))
        #expect(session.isDirty)
        #expect(!controller.textView.isEditable)
        manager.endUndoGrouping()
        manager.undo()
        manager.beginUndoGrouping()
        #expect(controller.textView.string == "- [ ] a\n")
        #expect(session.setTask(atLine: 0, to: .inProgress))
        #expect(controller.textView.string == "- [@] a\n")
        #expect(!controller.textView.isEditable)
    }

    @Test func aTaskDoesNotChangeInAReadOnlyEditor() {
        let (controller, session, _, _) = makeController(
            "- [ ] a\n", configuration: EditorConfiguration(isEditable: false))
        controller.update(configuration: EditorConfiguration(isEditable: false), appearance: .light)
        _ = session.toggleTask(atLine: 0)
        _ = session.setTask(atLine: 0, to: .inProgress)
        #expect(controller.textView.string == "- [ ] a\n")
        #expect(!session.isDirty)
    }

    @Test func theGutterIsShownWhenTheConfigurationAsksForLineNumbers() {
        var configuration = EditorConfiguration()
        let (controller, _, _, _) = makeController("a\nb\nc\n", configuration: configuration)
        #expect(!controller.scrollView.rulersVisible)
        configuration.showsLineNumbers = true
        controller.update(configuration: configuration, appearance: .light)
        #expect(controller.scrollView.rulersVisible)
        #expect(controller.scrollView.verticalRulerView is LineNumberRulerView)
        configuration.showsLineNumbers = false
        controller.update(configuration: configuration, appearance: .light)
        #expect(!controller.scrollView.rulersVisible)
    }

    /// The numbers the gutter draws for `text` in a narrow window.
    private func gutterLines(_ text: String) -> [Int] {
        var configuration = EditorConfiguration()
        configuration.showsLineNumbers = true
        let (controller, _, _, _) = makeController(text, configuration: configuration)
        controller.scrollView.frame = NSRect(x: 0, y: 0, width: 240, height: 600)
        controller.scrollView.layoutSubtreeIfNeeded()
        let ruler = controller.scrollView.verticalRulerView as? LineNumberRulerView
        return ruler?.visibleNumbers().map(\.line) ?? []
    }

    @Test func theGutterNumbersEveryLogicalLineOnce() {
        let wrapped = String(repeating: "word ", count: 60)
        #expect(gutterLines("a\nb\n\nc") == [0, 1, 2, 3])
        #expect(gutterLines("first\n\(wrapped)\nlast") == [0, 1, 2])
    }

    @Test func theGutterNumbersTheFinalEmptyLine() {
        #expect(gutterLines("a\n") == [0, 1])
        #expect(gutterLines("a\nb\n") == [0, 1, 2])
        #expect(gutterLines("\n") == [0, 1])
        #expect(gutterLines("") == [0])
    }

    /// The baselines of the numbers of `text` after the caret visited each of `carets` (in that order).
    private func gutterBaselines(_ text: String, lineHeight: CGFloat, carets: [Int]) -> [[CGFloat]] {
        var configuration = EditorConfiguration()
        configuration.showsLineNumbers = true
        configuration.lineHeight = lineHeight
        let (controller, _, _, _) = makeController(text, configuration: configuration)
        controller.scrollView.frame = NSRect(x: 0, y: 0, width: 240, height: 600)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 400, height: 600), styleMask: [.titled], backing: .buffered,
            defer: false)
        window.contentView = controller.scrollView
        window.makeFirstResponder(controller.textView)
        controller.scrollView.layoutSubtreeIfNeeded()
        guard let ruler = controller.scrollView.verticalRulerView as? LineNumberRulerView else { return [] }
        return carets.map { caret in
            controller.textView.setSelectedRange(NSRange(location: caret, length: 0))
            return ruler.visibleNumbers().map(\.baseline)
        }
    }

    @Test func theNumberOfTheLastEmptyLineStaysPutWhenTheCaretMoves() {
        for lineHeight: CGFloat in [24, 30] {
            for text in ["a\nb\n", "a\nb\n\n\n", "a\nb\n\n\n\n\n"] {
                let end = (text as NSString).length
                // From the last line up and down again, onto every line.
                let carets = [end] + Array(stride(from: end - 1, through: 0, by: -1)) + [end]
                let all = gutterBaselines(text, lineHeight: lineHeight, carets: carets)
                let first = all[0]
                #expect(first.count == text.filter { $0 == "\n" }.count + 1)
                let step = first[1] - first[0]
                for baselines in all {
                    #expect(baselines == first, "caret moved the numbers of \(text.debugDescription)")
                    // Equal spacing: the numbers never overlap.
                    #expect(zip(baselines, baselines.dropFirst()).allSatisfy { $1 - $0 == step })
                }
            }
        }
    }

    @Test func theNumbersOfTheLastLinesFollowTypingOnTheLastLine() {
        var configuration = EditorConfiguration()
        configuration.showsLineNumbers = true
        configuration.lineHeight = 24
        let (controller, _, _, _) = makeController("a\n\n\n", configuration: configuration)
        controller.scrollView.frame = NSRect(x: 0, y: 0, width: 240, height: 600)
        controller.scrollView.layoutSubtreeIfNeeded()
        guard let ruler = controller.scrollView.verticalRulerView as? LineNumberRulerView else { return }
        let textView = controller.textView
        textView.insertText("b", replacementRange: textView.selectedRange())
        textView.setSelectedRange(NSRange(location: 2, length: 0))
        textView.setSelectedRange(NSRange(location: (textView.string as NSString).length, length: 0))
        let numbers = ruler.visibleNumbers()
        #expect(numbers.map(\.line) == [0, 1, 2, 3])
        #expect(zip(numbers, numbers.dropFirst()).allSatisfy { $1.baseline - $0.baseline == 24 })
    }

    @Test func enterContinuesAList() {
        let (controller, session, _, _) = makeController("- a")
        let handled = controller.textView(controller.textView, doCommandBy: #selector(NSResponder.insertNewline(_:)))
        #expect(handled)
        #expect(controller.textView.string == "- a\n- ")
        #expect(controller.textView.selectedRange() == NSRange(location: 6, length: 0))
        #expect(session.isDirty)
    }

    @Test func enterInAPlainParagraphIsLeftToAppKit() {
        let (controller, _, _, _) = makeController("text")
        #expect(!controller.textView(controller.textView, doCommandBy: #selector(NSResponder.insertNewline(_:))))
        #expect(controller.textView.string == "text")
    }

    @Test func enterInACodeBlockIsLeftToAppKit() {
        let (controller, _, _, _) = makeController("```\n- a")
        #expect(!controller.textView(controller.textView, doCommandBy: #selector(NSResponder.insertNewline(_:))))
    }

    @Test func enterOnAnEmptyItemEndsTheList() {
        let (controller, _, _, _) = makeController("- a\n- ")
        _ = controller.textView(controller.textView, doCommandBy: #selector(NSResponder.insertNewline(_:)))
        #expect(controller.textView.string == "- a\n")
    }

    @Test func tabAndBacktabIndentItems() {
        let (controller, _, _, _) = makeController("- a\n- b")
        #expect(controller.textView(controller.textView, doCommandBy: #selector(NSResponder.insertTab(_:))))
        #expect(controller.textView.string == "- a\n    - b")
        #expect(controller.textView(controller.textView, doCommandBy: #selector(NSResponder.insertBacktab(_:))))
        #expect(controller.textView.string == "- a\n- b")
    }

    @Test func typingABracketCompletesIt() {
        let (controller, _, _, _) = makeController("a ")
        let allowed = controller.textView(
            controller.textView, shouldChangeTextIn: NSRange(location: 2, length: 0), replacementString: "(")
        #expect(!allowed)
        #expect(controller.textView.string == "a ()")
        #expect(controller.textView.selectedRange() == NSRange(location: 3, length: 0))
    }

    @Test func typingALetterIsLeftAlone() {
        let (controller, _, _, _) = makeController("a ")
        #expect(
            controller.textView(
                controller.textView, shouldChangeTextIn: NSRange(location: 2, length: 0), replacementString: "b"))
    }

    @Test func backspaceRemovesAnEmptyPair() {
        let (controller, _, _, _) = makeController("a ()", selection: NSRange(location: 3, length: 0))
        #expect(controller.textView(controller.textView, doCommandBy: #selector(NSResponder.deleteBackward(_:))))
        #expect(controller.textView.string == "a ")
    }

    @Test func shortcutsWrapTheSelection() {
        let (controller, _, _, _) = makeController("word", selection: NSRange(location: 0, length: 4))
        #expect(controller.textView.shortcutHandler?(KeyChord("b", .command)) == true)
        #expect(controller.textView.string == "**word**")
        #expect(controller.textView.selectedRange() == NSRange(location: 2, length: 4))
        #expect(controller.textView.shortcutHandler?(KeyChord("b", .command)) == true)
        #expect(controller.textView.string == "word")
    }

    @Test func commandEnterTogglesATask() {
        let (controller, session, _, _) = makeController("- [ ] a", selection: NSRange(location: 7, length: 0))
        #expect(controller.textView.shortcutHandler?(KeyChord("return", .command)) == true)
        #expect(controller.textView.string == "- [x] a done:\(EditorContext.todayText())")
        #expect(session.isDirty)
    }

    @Test func commandEnterUsesTheCustomTaskToggleToo() {
        var configuration = EditorConfiguration()
        var calls: [Int] = []
        configuration.taskToggle = { _, box in
            calls.append(box)
            return TextEdit(
                range: NSRange(location: box + 1, length: 1), replacement: "@",
                selection: NSRange(location: 0, length: 0))
        }
        let (controller, _, _, _) = makeController(
            "a\n- [ ] b", selection: NSRange(location: 8, length: 0), configuration: configuration)
        #expect(controller.textView.shortcutHandler?(KeyChord("return", .command)) == true)
        #expect(controller.textView.string == "a\n- [@] b")
        #expect(calls == [4])
        // A line that is not a task goes the ordinary way.
        controller.textView.setSelectedRange(NSRange(location: 1, length: 0))
        #expect(controller.textView.shortcutHandler?(KeyChord("return", .command)) == false)
        #expect(calls == [4])
    }

    @Test func aNewViewGetsTheEditsOfTheOldOne() {
        let (controller, session, _, _) = makeController("a")
        controller.textView.insertText("b", replacementRange: NSRange(location: 1, length: 0))
        let second = EditorController(session: session, configuration: EditorConfiguration(), appearance: .light)
        #expect(second.textView.string == "ab")
        _ = controller
    }

    @Test func aKeyThatOnlyMovesTheSelectionIsNotAnEdit() {
        let table = "| a | b |\n| - | - |\n| c | d |"
        let (controller, session, _, _) = makeController(table, selection: NSRange(location: 2, length: 0))
        #expect(controller.textView(controller.textView, doCommandBy: #selector(NSResponder.insertTab(_:))))
        #expect(controller.textView.selectedRange() == NSRange(location: 6, length: 1))
        #expect(!session.isDirty)
        // A closing bracket typed in front of the completed one only jumps over it.
        let (second, secondSession, _, _) = makeController("(a)", selection: NSRange(location: 2, length: 0))
        let allowed = second.textView(
            second.textView, shouldChangeTextIn: NSRange(location: 2, length: 0), replacementString: ")")
        #expect(!allowed)
        #expect(second.textView.selectedRange() == NSRange(location: 3, length: 0))
        #expect(second.textView.string == "(a)")
        #expect(!secondSession.isDirty)
    }

    @Test func anotherSessionForTheSameViewTakesOver() {
        let (controller, first, _, _) = makeController("one")
        controller.textView.insertText("!", replacementRange: NSRange(location: 3, length: 0))
        let second = EditorSession(text: "two", clock: ManualClock())
        controller.use(second)
        #expect(controller.textView.string == "two")
        #expect(!second.isDirty)
        controller.textView.insertText("?", replacementRange: NSRange(location: 3, length: 0))
        #expect(second.isDirty)
        // The first session keeps what its view had.
        let again = StringBuffer()
        first.attach(again)
        #expect(again.text == "one!")
        #expect(first.isDirty)
    }

    @Test func aNewFontSizeKeepsTheFontsOfTheSyntax() throws {
        let (controller, _, _, _) = makeController("# Title\n\ntext **bold**\n")
        var configuration = EditorConfiguration()
        configuration.fontSize = 20
        controller.update(configuration: configuration, appearance: .light)
        let storage = try #require(controller.textView.textStorage)
        let string = storage.string as NSString
        let title = try #require(
            storage.attribute(.font, at: string.range(of: "Title").location, effectiveRange: nil) as? NSFont)
        let bold = try #require(
            storage.attribute(.font, at: string.range(of: "bold").location, effectiveRange: nil) as? NSFont)
        let plain = try #require(
            storage.attribute(.font, at: string.range(of: "text").location, effectiveRange: nil) as? NSFont)
        #expect(title.pointSize == 26)
        #expect(bold.pointSize == 20)
        #expect(bold.fontDescriptor.symbolicTraits.contains(.bold))
        #expect(plain.pointSize == 20)
        #expect(!plain.fontDescriptor.symbolicTraits.contains(.bold))
    }

    @Test func aNewLineWidthMovesTheInsets() {
        let (controller, _, _, _) = makeController("text")
        controller.textView.setFrameSize(NSSize(width: 2000, height: 600))
        let narrow = controller.textView.textContainerInset.width
        #expect(narrow > 24)
        var configuration = EditorConfiguration()
        configuration.lineWidth = nil
        controller.update(configuration: configuration, appearance: .light)
        #expect(controller.textView.textContainerInset.width == 24)
    }

    @Test func anUnknownShortcutIsNotHandled() {
        let (controller, _, _, _) = makeController("word")
        #expect(controller.textView.shortcutHandler?(KeyChord("q", .command)) == false)
    }

    @Test func typingStartsTheAutosave() async {
        let (controller, session, recorder, clock) = makeController("a")
        controller.textView.insertText("b", replacementRange: NSRange(location: 1, length: 0))
        #expect(session.isDirty)
        await waitForSleepers(clock, count: 2)
        clock.advance(by: .seconds(1))
        await settle()
        #expect(recorder.saves.map(\.text) == ["ab"])
    }

    @Test func aChangeFromDiskIsMergedAndKeepsTheCaret() {
        let (controller, session, recorder, _) = makeController(
            "one\ntwo\nthree", selection: NSRange(location: 12, length: 0))
        let result = session.externalChange("one\n2\nthree")
        guard case .merged = result else {
            Issue.record("not merged: \(result)")
            return
        }
        #expect(controller.textView.string == "one\n2\nthree")
        // The caret was in "three" and stays in it.
        #expect(controller.textView.selectedRange() == NSRange(location: 10, length: 0))
        #expect(!session.isDirty)
        #expect(recorder.saves.isEmpty)
        // The merged text is styled like the rest.
        controller.core.highlight.styleAllNow()
    }

    @Test func aChangeFromDiskWithUnsavedEditsIsAConflict() {
        let (controller, session, recorder, _) = makeController("one")
        controller.textView.insertText("!", replacementRange: NSRange(location: 3, length: 0))
        let result = session.externalChange("one two")
        guard case .conflict(let conflict) = result else {
            Issue.record("not a conflict: \(result)")
            return
        }
        #expect(conflict.local == "one!")
        #expect(controller.textView.string == "one!")
        #expect(recorder.events.contains(.conflictDetected(conflict)))
        session.resolveConflict(.useDisk)
        #expect(controller.textView.string == "one two")
    }

    @Test func openingOtherTextReplacesTheView() {
        let (controller, session, _, _) = makeController("one")
        session.open(text: "# Two")
        #expect(controller.textView.string == "# Two")
        #expect(controller.textView.selectedRange() == NSRange(location: 0, length: 0))
        #expect(!session.isDirty)
    }

    @Test func aNewThemeChangesTheColors() {
        let (controller, _, _, _) = makeController("text")
        let light = controller.textView.backgroundColor
        var configuration = EditorConfiguration()
        configuration.theme = .paper
        controller.update(configuration: configuration, appearance: .dark)
        #expect(controller.textView.backgroundColor != light)
    }

    @Test func theLineWidthCentersTheText() {
        let (controller, _, _, _) = makeController("text")
        controller.textView.setFrameSize(NSSize(width: 2000, height: 600))
        let columns = CGFloat(72)
        let expected = (2000 - columns * controller.core.style.characterWidth) / 2
        #expect(abs(controller.textView.textContainerInset.width - expected) < 0.5)
        controller.textView.setFrameSize(NSSize(width: 300, height: 600))
        #expect(controller.textView.textContainerInset.width == 24)
    }
}
#endif
