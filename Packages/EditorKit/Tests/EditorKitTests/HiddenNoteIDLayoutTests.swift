#if canImport(AppKit)
import AppKit
import Foundation
import Testing

@testable import EditorKit

/// The editor leaves the lines of the stable ID out of the layout and keeps the caret out of them, while the text
/// (and so the saved file) keeps them byte for byte.
@MainActor @Suite(.serialized) struct HiddenNoteIDLayoutTests {
    private static let id = "0b7e7c1a-4f3e-4b8e-9c1d-2a3b4c5d6e7f"

    @MainActor
    private final class Fixture {
        let controller: EditorController
        let window: NSWindow

        init(_ text: String, configuration: EditorConfiguration = EditorConfiguration()) {
            let session = EditorSession(text: text, clock: ManualClock())
            controller = EditorController(session: session, configuration: configuration, appearance: .light)
            window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 520, height: 400), styleMask: [.titled], backing: .buffered,
                defer: true)
            window.isReleasedWhenClosed = false
            window.contentView = controller.scrollView
            window.makeFirstResponder(controller.textView)
            controller.scrollView.layoutSubtreeIfNeeded()
        }

        var textView: EditorTextView { controller.textView }

        /// The UTF-16 ranges of the laid out paragraphs of the whole text.
        func laidOut() -> [NSRange] {
            let manager = textView.textLayoutManager!
            let content = manager.textContentManager!
            manager.ensureLayout(for: content.documentRange)
            var ranges: [NSRange] = []
            manager.enumerateTextLayoutFragments(from: content.documentRange.location, options: []) { fragment in
                let range = fragment.rangeInElement
                let start = content.offset(from: content.documentRange.location, to: range.location)
                let end = content.offset(from: content.documentRange.location, to: range.endLocation)
                ranges.append(NSRange(location: start, length: end - start))
                return true
            }
            return ranges
        }

        func settle() async {
            for _ in 0..<5 { await Task.yield() }
            await withCheckedContinuation { continuation in DispatchQueue.main.async { continuation.resume() } }
            textView.textLayoutManager?.textViewportLayoutController.layoutViewport()
        }

        func close() { window.close() }
    }

    private func overlaps(_ ranges: [NSRange], _ hidden: NSRange) -> Bool {
        ranges.contains { NSIntersectionRange($0, hidden).length > 0 }
    }

    @Test("the ID line is not laid out, the other lines are, the text keeps it")
    func idLineIsNotLaidOut() async {
        let text = "---\ntitle: Plan\nnote62-id: \(Self.id)\n---\n# Plan\n\nBody\n"
        let fixture = Fixture(text)
        defer { fixture.close() }
        await fixture.settle()
        let hidden = (text as NSString).range(of: "note62-id: \(Self.id)\n")
        let ranges = fixture.laidOut()
        #expect(!overlaps(ranges, hidden))
        #expect(ranges.contains { $0.location == 0 })
        #expect(ranges.contains { NSMaxRange($0) == (text as NSString).length })
        #expect(fixture.textView.string == text)
        #expect(fixture.controller.core.session.text == text)
    }

    @Test("a frontmatter of only the ID is not laid out at all")
    func wholeFrontmatterIsNotLaidOut() async {
        let text = "---\nnote62-id: \(Self.id)\n---\n# Plan\n"
        let fixture = Fixture(text)
        defer { fixture.close() }
        await fixture.settle()
        let hidden = NSRange(location: 0, length: ("---\nnote62-id: \(Self.id)\n---\n" as NSString).length)
        #expect(!overlaps(fixture.laidOut(), hidden))
    }

    @Test("the caret moving into the ID line goes past it, moving back goes before it")
    func caretSkipsTheLine() async {
        let text = "---\ntitle: Plan\nnote62-id: \(Self.id)\ntags: a\n---\nBody\n"
        let fixture = Fixture(text)
        defer { fixture.close() }
        await fixture.settle()
        let string = text as NSString
        let hidden = string.range(of: "note62-id: \(Self.id)\n")
        let textView = fixture.textView
        textView.setSelectedRange(NSRange(location: hidden.location - 1, length: 0))
        textView.moveDown(nil)
        #expect(!NSLocationInRange(textView.selectedRange().location, hidden))
        #expect(textView.selectedRange().location >= NSMaxRange(hidden))
        textView.setSelectedRange(NSRange(location: NSMaxRange(hidden), length: 0))
        textView.moveLeft(nil)
        #expect(textView.selectedRange() == NSRange(location: hidden.location - 1, length: 0))
    }

    @Test("an ID that turns invalid by an edit is shown again, a valid one typed in is hidden")
    func editShowsAndHides() async {
        let text = "---\ntitle: Plan\nnote62-id: \(Self.id)\n---\nBody\n"
        let fixture = Fixture(text)
        defer { fixture.close() }
        await fixture.settle()
        let string = text as NSString
        let line = string.range(of: "note62-id: \(Self.id)\n")
        // Another edit (in the title line) breaks the ID by adding a second key: the YAML is invalid.
        let title = string.range(of: "title: Plan\n")
        fixture.textView.insertText("note62-id: x\n", replacementRange: NSRange(location: NSMaxRange(title), length: 0))
        await fixture.settle()
        #expect(fixture.controller.core.hiddenLines.range == nil)
        let shown = (fixture.textView.string as NSString).range(of: "note62-id: \(Self.id)\n")
        #expect(fixture.laidOut().contains { NSIntersectionRange($0, shown).length > 0 })
        // Undo the extra line: the ID is valid and hidden again.
        fixture.textView.insertText(
            "", replacementRange: NSRange(location: NSMaxRange(title), length: ("note62-id: x\n" as NSString).length))
        await fixture.settle()
        #expect(fixture.controller.core.hiddenLines.range == line)
        #expect(!overlaps(fixture.laidOut(), line))
    }

    @Test("plain text shows everything")
    func plainTextShowsTheLine() async {
        let text = "---\nnote62-id: \(Self.id)\n---\n"
        var configuration = EditorConfiguration()
        configuration.isPlainText = true
        let fixture = Fixture(text, configuration: configuration)
        defer { fixture.close() }
        await fixture.settle()
        #expect(fixture.controller.core.hiddenLines.range == nil)
    }
}
#endif
