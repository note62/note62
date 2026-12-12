import Foundation
import Testing

@testable import EditorKit

/// A buffer that records the scroll requests of the session.
@MainActor
private final class ScrollBuffer: EditorBuffer {
    var text = ""
    var line = 0.0
    var scrolled: [Double] = []
    func replace(_ range: NSRange, with replacement: String) {}
    func load(_ text: String) {}
    func topLine() -> Double { line }
    func scroll(toTopLine line: Double) { scrolled.append(line) }
}

@MainActor @Suite struct EditorScrollSessionTests {
    @Test func theSessionAsksTheBufferForTheTopLineAndScrollsIt() {
        let session = EditorSession(text: "a\nb\nc\n", clock: ManualClock())
        #expect(session.topLine() == 0)  // no buffer yet
        session.scroll(toTopLine: 2)  // nothing to scroll, no crash
        let buffer = ScrollBuffer()
        session.attach(buffer)
        buffer.line = 1.5
        #expect(session.topLine() == 1.5)
        session.scroll(toTopLine: 2.25)
        #expect(buffer.scrolled == [2.25])
    }
}

#if canImport(AppKit)
import AppKit
import ThemeKit

@MainActor @Suite struct EditorScrollTests {
    private func makeController(_ text: String) -> (EditorController, EditorSession) {
        let session = EditorSession(text: text, clock: ManualClock())
        let controller = EditorController(session: session, configuration: EditorConfiguration(), appearance: .light)
        controller.scrollView.frame = NSRect(x: 0, y: 0, width: 240, height: 200)
        controller.scrollView.layoutSubtreeIfNeeded()
        return (controller, session)
    }

    private func userScroll(_ controller: EditorController, to y: CGFloat) {
        let clip = controller.scrollView.contentView
        clip.scroll(to: NSPoint(x: 0, y: y))
        controller.scrollView.reflectScrolledClipView(clip)
    }

    /// 59 short lines and one long line (line 30) that wraps into several visual lines in the narrow window: 60 source lines.
    private var text: String {
        let wrapped = String(repeating: "word ", count: 80)
        return (0..<30).map { "line \($0)" }.joined(separator: "\n") + "\n\(wrapped)\n"
            + (31..<60).map { "line \($0)" }.joined(separator: "\n")
    }

    @Test func topLineCountsSourceLinesNotWrappedOnes() {
        let (controller, _) = makeController(text)
        #expect(controller.topLine() == 0)
        controller.scroll(toTopLine: 10)
        #expect(abs(controller.topLine() - 10) < 0.01)
        // Below the wrapped paragraph the number keeps counting source lines.
        controller.scroll(toTopLine: 40)
        #expect(abs(controller.topLine() - 40) < 0.01)
    }

    @Test func aPositionInsideAWrappedLineIsFractional() {
        let (controller, _) = makeController(text)
        controller.scroll(toTopLine: 30.5)
        let line = controller.topLine()
        #expect(line >= 30 && line < 31)
        #expect(abs(line - 30.5) < 0.05, "\(line)")
    }

    @Test func scrollingBeyondTheEndStopsAtTheEnd() {
        let (controller, _) = makeController(text)
        controller.scroll(toTopLine: 10_000)
        let clip = controller.scrollView.contentView
        let maximum = max(0, controller.textView.frame.height - clip.bounds.height)
        #expect(clip.bounds.origin.y <= maximum + 0.5)
        // Stopped at the end: the top is in the last third, not wrapped back to the start.
        #expect(controller.topLine() >= 40 && controller.topLine() < 60, "\(controller.topLine())")
    }

    @Test func invalidLinesAreIgnored() {
        let (controller, _) = makeController(text)
        controller.scroll(toTopLine: 20)
        let before = controller.scrollView.contentView.bounds.origin.y
        controller.scroll(toTopLine: .nan)
        controller.scroll(toTopLine: -3)
        controller.scroll(toTopLine: .infinity)
        #expect(controller.scrollView.contentView.bounds.origin.y == before)
    }

    @Test func theUserScrollIsReportedAndTheRequestedOneIsNot() {
        let (controller, session) = makeController(text)
        var reported: [Double] = []
        session.onScroll = { reported.append($0) }
        userScroll(controller, to: 300)
        #expect(reported.count == 1)
        #expect(abs((reported.first ?? -1) - controller.topLine()) < 0.001)
        // The scroll the preview asked for comes back as a bounds change: it must not be reported (echo).
        controller.scroll(toTopLine: 5)
        #expect(reported.count == 1)
    }

    @Test func nothingIsReportedAfterTheListenerIsRemoved() {
        let (controller, session) = makeController(text)
        var count = 0
        session.onScroll = { _ in count += 1 }
        session.onScroll = nil
        userScroll(controller, to: 300)
        #expect(count == 0)
    }

    @Test func editingTheTextRebuildsTheLineMapping() {
        let (controller, _) = makeController("a\nb\nc\n")
        controller.scroll(toTopLine: 1)
        controller.textView.string = (0..<80).map { "row \($0)" }.joined(separator: "\n")
        // A stale line mapping would put line 50 far from the top (the old text had 4 lines).
        controller.textView.textLayoutManager?.ensureLayout(for: controller.textView.textLayoutManager!.documentRange)
        controller.scrollView.layoutSubtreeIfNeeded()
        controller.scroll(toTopLine: 50)
        #expect(abs(controller.topLine() - 50) < 0.01)
    }
}
#endif
