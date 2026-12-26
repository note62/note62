#if canImport(AppKit)
import AppKit
import Foundation
import Testing

@testable import EditorKit

/// The arrows up and down keep their column over shorter visual lines (#1358).
@MainActor @Suite(.serialized) struct ArrowColumnTests {
    private static let long = "alpha beta gamma delta epsilon zeta eta theta iota kappa lambda"
    /// Long and short paragraphs by turns.
    private static let plain = long + "\nab\n" + long + "\nab\n" + long + "\n"
    private static let table =
        "| A | B | C | D |\n|---|---|---|---|\n"
        + (1...6).map { index in
            "| Item \(index) | [[note-\(index)|Alias \(index)]] | [open]{.badge .green} | alpha beta gamma delta "
                + "epsilon zeta eta theta iota kappa lambda mu nu xi omicron |\n"
        }.joined()

    @MainActor private final class Editor {
        let controller: EditorController
        let window: NSWindow
        var textView: EditorTextView { controller.textView }
        var manager: NSTextLayoutManager { textView.textLayoutManager! }

        init(_ text: String, width: CGFloat = 900, height: CGFloat = 600) {
            let session = EditorSession(text: text, clock: ManualClock())
            controller = EditorController(session: session, configuration: EditorConfiguration(), appearance: .light)
            controller.core.highlight.styleAllNow()
            window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: width, height: height), styleMask: [.titled],
                backing: .buffered, defer: true)
            window.isReleasedWhenClosed = false
            window.contentView = controller.scrollView
            controller.scrollView.frame = NSRect(x: 0, y: 0, width: width, height: height)
            controller.scrollView.layoutSubtreeIfNeeded()
            window.makeFirstResponder(controller.textView)
            manager.ensureLayout(for: manager.documentRange)
        }

        /// Where the caret at `offset` is drawn, from the left of the text.
        func x(_ offset: Int) -> CGFloat {
            var found: CGFloat = -1
            let location = manager.location(manager.documentRange.location, offsetBy: offset)!
            let range = NSTextRange(location: location)
            manager.enumerateTextSegments(in: range, type: .standard, options: []) { _, frame, _, _ in
                found = frame.minX
                return false
            }
            return found
        }

        var caret: Int { textView.selectedRange().location }

        func place(_ offset: Int) {
            textView.setSelectedRange(NSRange(location: offset, length: 0))
        }

        func press(_ selector: Selector, _ times: Int = 1) {
            for _ in 0..<times { textView.doCommand(by: selector) }
        }
    }

    private let down = #selector(NSResponder.moveDown(_:))
    private let up = #selector(NSResponder.moveUp(_:))
    private let downSelecting = #selector(NSResponder.moveDownAndModifySelection(_:))
    private let upSelecting = #selector(NSResponder.moveUpAndModifySelection(_:))

    private func start(of paragraph: Int, in text: String) -> Int {
        text.components(separatedBy: "\n").prefix(paragraph).reduce(0) { $0 + ($1 as NSString).length + 1 }
    }

    /// The column is that of `offset`: within half a character of the monospaced or proportional font.
    private func isColumn(_ editor: Editor, _ offset: Int, of x: CGFloat) -> Bool {
        abs(editor.x(offset) - x) < 8
    }

    @Test func downAndUpKeepTheColumnOverShortLines() {
        let editor = Editor(Self.plain)
        editor.place(30)
        let x = editor.x(30)
        editor.press(down, 2)
        #expect(isColumn(editor, editor.caret, of: x), "down to \(editor.caret)")
        #expect(editor.caret > start(of: 2, in: Self.plain))
        editor.press(down, 2)
        #expect(isColumn(editor, editor.caret, of: x), "down to \(editor.caret)")
        #expect(editor.caret > start(of: 4, in: Self.plain))
        editor.press(up, 4)
        #expect(editor.caret == 30)
    }

    @Test(arguments: [CGFloat(560), 620, 680], [false, true])
    func aWrappedTableRowKeepsTheColumn(width: CGFloat, typed: Bool) {
        let editor = Editor(Self.table, width: width)
        let row = start(of: 3, in: Self.table)
        editor.place(row + 30)
        if typed { editor.textView.insertText("x", replacementRange: editor.textView.selectedRange()) }
        let from = editor.caret
        let x = editor.x(from)
        // Down over the visual lines of the row and into the next one.
        let next = start(of: 4, in: editor.textView.string)
        var steps = 0
        while editor.caret < next, steps < 4 {
            editor.press(down)
            steps += 1
        }
        #expect(steps > 1, "the row does not wrap")
        #expect(isColumn(editor, editor.caret, of: x), "x \(editor.x(editor.caret)) instead of \(x)")
        editor.press(up, steps)
        #expect(editor.caret == from)
    }

    @Test func shiftKeepsTheColumn() {
        let editor = Editor(Self.plain)
        editor.place(30)
        let x = editor.x(30)
        editor.press(downSelecting, 4)
        var selection = editor.textView.selectedRange()
        #expect(selection.location == 30)
        #expect(isColumn(editor, NSMaxRange(selection), of: x), "selection \(selection)")
        editor.press(upSelecting, 2)
        selection = editor.textView.selectedRange()
        #expect(isColumn(editor, NSMaxRange(selection), of: x), "selection \(selection)")
        editor.press(upSelecting, 2)
        #expect(editor.textView.selectedRange() == NSRange(location: 30, length: 0))
    }

    @Test func shiftUpwardsKeepsTheColumn() {
        let editor = Editor(Self.plain)
        let from = start(of: 4, in: Self.plain) + 30
        editor.place(from)
        let x = editor.x(from)
        editor.press(upSelecting, 4)
        let selection = editor.textView.selectedRange()
        #expect(NSMaxRange(selection) == from)
        #expect(isColumn(editor, selection.location, of: x), "selection \(selection)")
    }

    @Test func anotherMoveStartsAnewColumn() {
        let editor = Editor(Self.plain)
        editor.place(30)
        editor.press(down)
        editor.press(#selector(NSResponder.moveLeft(_:)))
        let x = editor.x(editor.caret)
        editor.press(down)
        #expect(isColumn(editor, editor.caret, of: x), "caret \(editor.caret)")
    }

    @Test func aClickOnTheSamePlaceStartsAnewColumn() {
        let editor = Editor(Self.plain)
        editor.place(30)
        editor.press(down)
        let caret = editor.caret
        editor.place(caret)
        let x = editor.x(caret)
        editor.press(down)
        #expect(isColumn(editor, editor.caret, of: x), "caret \(editor.caret)")
    }

    @Test func typingStartsAnewColumn() {
        let editor = Editor(Self.plain)
        editor.place(30)
        editor.press(down)
        editor.textView.insertText("x", replacementRange: editor.textView.selectedRange())
        let x = editor.x(editor.caret)
        editor.press(down)
        #expect(isColumn(editor, editor.caret, of: x), "caret \(editor.caret)")
    }

    @Test func aSoftWrapEndKeepsItsColumn() {
        let wrapped = String(repeating: Self.long + " ", count: 3)
        let text = wrapped + "\nab\n" + wrapped
        let editor = Editor(text, width: 560)
        editor.place(0)
        editor.press(#selector(NSResponder.moveToRightEndOfLine(_:)))
        let end = editor.textView.firstRect(forCharacterRange: editor.textView.selectedRange(), actualRange: nil)
        editor.press(down, 2)
        editor.press(up, 2)
        let back = editor.textView.firstRect(forCharacterRange: editor.textView.selectedRange(), actualRange: nil)
        #expect(abs(back.minX - end.minX) < 8 && back.minY == end.minY, "\(back) instead of \(end)")
    }

    @Test func rightToLeftTextKeepsTheColumn() {
        let long = String(repeating: "אבגדה וזחטי כלמנס ", count: 4)
        let text = long + "\nאב\n" + long + "\n"
        let editor = Editor(text)
        editor.place(30)
        let x = editor.x(30)
        editor.press(down, 2)
        #expect(editor.caret > start(of: 2, in: text))
        #expect(isColumn(editor, editor.caret, of: x), "x \(editor.x(editor.caret)) instead of \(x)")
        editor.press(up, 2)
        #expect(editor.caret == 30)
    }

    @Test func pageKeysKeepTheColumn() {
        let text = String(repeating: Self.long + "\nab\n", count: 60)
        let editor = Editor(text, height: 200)
        editor.place(30)
        let x = editor.x(30)
        editor.press(#selector(NSResponder.pageDown(_:)))
        editor.press(down)
        if editor.x(editor.caret) < x - 8 { editor.press(down) }
        #expect(editor.caret > 30)
        #expect(isColumn(editor, editor.caret, of: x), "caret \(editor.caret) at \(editor.x(editor.caret))")
    }

    @Test func theArrowsOfTheSuggestionsMoveTheListOnly() async throws {
        let editor = Editor("alpha\n\nbeta\n")
        editor.controller.core.session.suggestionProvider = { _ in
            ["gamma", "delta"].map { LinkSuggestion(kind: .note, title: $0) }
        }
        editor.place(6)
        editor.textView.insertText("[[", replacementRange: editor.textView.selectedRange())
        for _ in 0..<500 where editor.controller.popup == nil {
            try await Task.sleep(for: .milliseconds(10))
        }
        let list = try #require(editor.controller.popup)
        let caret = editor.caret
        editor.press(down)
        #expect(list.model.selected == 1)
        #expect(editor.caret == caret)
    }
}
#endif
