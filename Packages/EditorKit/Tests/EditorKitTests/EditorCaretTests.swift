#if canImport(AppKit)
import AppKit
import Testing

@testable import EditorKit

@MainActor
@Suite("Caret height")
struct EditorCaretTests {
    private let lineHeight: CGFloat = 36
    private let body = NSFont.systemFont(ofSize: 14)
    private let heading = NSFont.boldSystemFont(ofSize: 28)

    /// A laid out text view: the first line is a heading, the second a body line, the third is empty.
    private func makeView() -> EditorTextView {
        let view = EditorTextView(usingTextLayoutManager: true)
        view.frame = NSRect(x: 0, y: 0, width: 500, height: 400)
        view.textContainerInset = NSSize(width: 10, height: 10)
        let style = NSMutableParagraphStyle()
        style.minimumLineHeight = lineHeight
        view.defaultParagraphStyle = style
        let text = NSMutableAttributedString(
            string: "Heading\nBody text\n\nLast",
            attributes: [.font: body, .paragraphStyle: style])
        text.addAttribute(.font, value: heading, range: NSRange(location: 0, length: 7))
        view.textStorage?.setAttributedString(text)
        view.typingAttributes = [.font: body, .paragraphStyle: style]
        view.textLayoutManager?.ensureLayout(for: view.textLayoutManager!.documentRange)
        return view
    }

    /// The rectangle AppKit would use for the caret at `location`: the whole line.
    private func fullRect(_ view: EditorTextView, at location: Int) -> NSRect {
        let manager = view.textLayoutManager!
        let start = manager.location(manager.documentRange.location, offsetBy: location)!
        var result = NSRect.zero
        let range = NSTextRange(location: start)
        manager.enumerateTextSegments(in: range, type: .standard, options: []) { _, frame, _, _ in
            result = frame.offsetBy(dx: view.textContainerOrigin.x, dy: view.textContainerOrigin.y)
            return false
        }
        return result
    }

    private func caret(_ view: EditorTextView, at location: Int) -> (full: NSRect, caret: NSRect) {
        view.setSelectedRange(NSRange(location: location, length: 0))
        let full = fullRect(view, at: location)
        return (full, view.caretRect(in: full))
    }

    private func height(of font: NSFont) -> CGFloat { font.ascender - font.descender }

    @Test("on a body line the caret is as high as the font, not the line")
    func bodyLine() {
        let view = makeView()
        let (full, rect) = caret(view, at: 12)
        #expect(full.height >= lineHeight - 1)
        #expect(abs(rect.height - height(of: body)) <= 1)
        #expect(rect.height < full.height - 4)
        #expect(rect.minY >= full.minY && rect.maxY <= full.maxY)
    }

    @Test("the caret sits on the baseline of the text")
    func baseline() {
        let view = makeView()
        let (_, rect) = caret(view, at: 12)
        let line = view.caretLine()
        #expect(line != nil)
        #expect(abs(rect.maxY + body.descender - (line?.baseline ?? -1000)) <= 1)
    }

    @Test("in a heading the caret has the height of the heading font")
    func headingLine() {
        let view = makeView()
        for location in [0, 3, 7] {
            let (_, rect) = caret(view, at: location)
            #expect(abs(rect.height - height(of: heading)) <= 1)
        }
    }

    @Test("on an empty line the caret follows the typing attributes")
    func emptyLine() {
        let view = makeView()
        let (full, rect) = caret(view, at: 18)
        #expect(abs(rect.height - height(of: body)) <= 1)
        #expect(rect.minY >= full.minY && rect.maxY <= full.maxY)
    }

    @Test("the caret keeps the horizontal position and width of AppKit's rectangle")
    func horizontal() {
        let view = makeView()
        let (full, rect) = caret(view, at: 4)
        #expect(rect.minX == full.minX)
        #expect(rect.width == full.width)
    }

    @Test("adjusting the rectangle again changes nothing")
    func idempotent() {
        let view = makeView()
        let (_, rect) = caret(view, at: 12)
        #expect(view.caretRect(in: rect) == rect)
    }

    @Test("at a soft wrap the caret stays on the visual line given by the affinity", arguments: [false, true])
    func softWrap(upstream: Bool) throws {
        let view = makeView()
        view.frame.size.width = 160
        view.textContainer?.containerSize = NSSize(width: 140, height: CGFloat.greatestFiniteMagnitude)
        view.textContainer?.widthTracksTextView = false
        let words = Array(repeating: "word", count: 30).joined(separator: " ")
        view.textStorage?.replaceCharacters(in: NSRange(location: 8, length: 9), with: words)
        let manager = try #require(view.textLayoutManager)
        manager.ensureLayout(for: manager.documentRange)
        let start = try #require(manager.location(manager.documentRange.location, offsetBy: 8))
        let fragment = try #require(manager.textLayoutFragment(for: start))
        let lines = fragment.textLineFragments
        try #require(lines.count > 1)
        let boundary = 8 + lines[0].characterRange.upperBound
        view.setSelectedRange(
            NSRange(location: boundary, length: 0), affinity: upstream ? .upstream : .downstream, stillSelecting: false)
        let expected = lines[upstream ? 0 : 1].typographicBounds.offsetBy(
            dx: view.textContainerOrigin.x + fragment.layoutFragmentFrame.minX,
            dy: view.textContainerOrigin.y + fragment.layoutFragmentFrame.minY)
        let line = try #require(view.caretLine())
        #expect(abs(line.bounds.minY - expected.minY) <= 0.5)
    }

    @Test("after a final line break the caret is on the empty last line, not the one above")
    func finalLineBreak() throws {
        let view = makeView()
        let storage = try #require(view.textStorage)
        storage.append(NSAttributedString(string: "\n", attributes: view.typingAttributes))
        let manager = try #require(view.textLayoutManager)
        manager.ensureLayout(for: manager.documentRange)
        let last = try #require(manager.location(manager.documentRange.location, offsetBy: storage.length - 2))
        let fragment = try #require(manager.textLayoutFragment(for: last))
        let lastText = fragment.layoutFragmentFrame.offsetBy(dx: 0, dy: view.textContainerOrigin.y)
        view.setSelectedRange(NSRange(location: storage.length, length: 0))
        // TextKit gives no line fragment there; without one the caret keeps AppKit's rectangle.
        if let line = view.caretLine() {
            #expect(line.bounds.minY >= lastText.minY + lineHeight - 1)
        }
    }
}
#endif
