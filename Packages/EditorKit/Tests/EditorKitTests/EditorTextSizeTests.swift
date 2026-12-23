#if canImport(AppKit)
import AppKit
import Foundation
import Testing
import ThemeKit

@testable import EditorKit

/// Another text size with a note open (docs/09). iPhone and iPad take the size from the system and go the same way
/// through `EditorCore` as the text size of the Mac.
@MainActor @Suite struct EditorTextSizeTests {
    private func makeController(_ text: String) -> (EditorController, EditorSession) {
        let session = EditorSession(text: text, clock: ManualClock())
        let controller = EditorController(
            session: session, configuration: EditorConfiguration(fontSize: 16), appearance: .light)
        return (controller, session)
    }

    private func pointSize(_ controller: EditorController, at index: Int) -> CGFloat? {
        (controller.textView.textStorage?.attribute(.font, at: index, effectiveRange: nil) as? NSFont)?.pointSize
    }

    @Test func theSelectionAndTheTextStayAndNothingIsMarkedAsChanged() {
        let (controller, session) = makeController("# Title\n\ntext\n")
        controller.textView.setSelectedRange(NSRange(location: 9, length: 4))
        let heading = pointSize(controller, at: 2) ?? 0

        controller.update(configuration: EditorConfiguration(fontSize: 50), appearance: .light)

        #expect(pointSize(controller, at: 9) == 50)
        // The heading grows in the same proportion as the text.
        #expect(abs((pointSize(controller, at: 2) ?? 0) / heading - 50 / 16) < 0.01)
        #expect(controller.textView.selectedRange() == NSRange(location: 9, length: 4))
        #expect(controller.textView.string == "# Title\n\ntext\n")
        #expect(!session.isDirty)
    }

    @Test func theUndoHistoryStays() {
        let (controller, session) = makeController("a")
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
        controller.textView.insertText("b", replacementRange: NSRange(location: 1, length: 0))
        manager.endUndoGrouping()
        #expect(session.isDirty)

        controller.update(configuration: EditorConfiguration(fontSize: 50), appearance: .light)

        #expect(manager.canUndo)
        manager.undo()
        #expect(controller.textView.string == "a")
    }

    @Test func theNoteIsRestyledOnlyWhenTheSizeChanges() {
        let storage = NSTextStorage()
        let core = EditorCore(
            storage: storage, session: EditorSession(text: "", clock: ManualClock()),
            configuration: EditorConfiguration(fontSize: 16), appearance: .light)
        #expect(!core.update(configuration: EditorConfiguration(fontSize: 16), appearance: .light))
        #expect(core.update(configuration: EditorConfiguration(fontSize: 50), appearance: .light))
    }

    @Test func aPlaceFarDownIsStyledWithoutWaitingForTheSlices() {
        let line = "plain text of one line\n"
        let text = String(repeating: line, count: 3_000) + "# Far\n"
        let storage = NSTextStorage()
        let highlight = HighlightController(storage: storage, style: EditorStyle(theme: .note62, appearance: .light))
        highlight.load(text)
        let heading = (text as NSString).length - 4
        #expect(highlight.styledEnd <= heading)

        highlight.style(through: heading)

        #expect(highlight.styledEnd > heading)
    }

    @Test func theEndOfTheNoteIsAPlaceToStyleUpToAsWell() {
        let text = String(repeating: "plain text of one line\n", count: 3_000) + "# Far\n"
        let storage = NSTextStorage()
        let highlight = HighlightController(storage: storage, style: EditorStyle(theme: .note62, appearance: .light))
        highlight.load(text)

        highlight.style(through: (text as NSString).length)

        #expect(highlight.styledEnd == (text as NSString).length)
    }

    /// The first line shown is found by its height alone: an indented continuation of a list item or a line written
    /// right to left does not reach the left margin.
    @Test(
        arguments: [
            "- an item that is long enough to wrap onto more lines of a narrow view, again and again\n",
            "שלום עולם\n",
        ])
    func theFirstLineShownIsFoundWithoutAGlyphAtTheMargin(line: String) throws {
        let (controller, _) = makeController(String(repeating: line, count: 20))
        controller.scrollView.setFrameSize(NSSize(width: 260, height: 400))
        controller.textView.setFrameSize(NSSize(width: 260, height: 400))
        let manager = try #require(controller.textView.textLayoutManager)
        manager.ensureLayout(for: manager.documentRange)
        var lines: [(index: Int, middle: CGFloat)] = []
        manager.enumerateTextLayoutFragments(from: manager.documentRange.location, options: []) { fragment in
            guard let start = fragment.textElement?.elementRange?.location else { return true }
            let base = manager.offset(from: manager.documentRange.location, to: start)
            for part in fragment.textLineFragments {
                let top = fragment.layoutFragmentFrame.minY + part.typographicBounds.minY
                lines.append((base + part.characterRange.location, top + part.typographicBounds.height / 2))
            }
            return true
        }
        let shown = lines[3]

        #expect(manager.firstIndex(atHeight: shown.middle) == shown.index)
    }
}
#endif
