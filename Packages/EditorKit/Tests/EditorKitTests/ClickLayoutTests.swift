#if canImport(AppKit)
import AppKit
import Foundation
import Testing

@testable import EditorKit

/// A click must not leave the line under the pointer without a layout (docs/04, "Výběr a vstup do editace"): a point
/// in such a place is answered with the end of the document and a double click selects up to it.
@MainActor @Suite struct ClickLayoutTests {
    private let text = "První řádek\nDruhý **řádek** se slovy\nTřetí řádek\nČtvrtý řádek\n"

    private func make() -> (EditorController, NSWindow) {
        let session = EditorSession(text: text)
        let controller = EditorController(session: session, configuration: EditorConfiguration(), appearance: .light)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 600, height: 400), styleMask: [.titled], backing: .buffered,
            defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = controller.scrollView
        controller.scrollView.frame = NSRect(x: 0, y: 0, width: 600, height: 400)
        controller.scrollView.layoutSubtreeIfNeeded()
        return (controller, window)
    }

    private func point(in controller: EditorController, ofLine line: Int) -> NSPoint {
        let manager = controller.textView.textLayoutManager!
        let content = manager.textContentManager!
        let string = text as NSString
        var offset = 0
        for _ in 0..<line { offset = NSMaxRange(string.lineRange(for: NSRange(location: offset, length: 0))) }
        let location = content.location(content.documentRange.location, offsetBy: offset + 3)!
        manager.ensureLayout(for: NSTextRange(location: location))
        let fragment = manager.textLayoutFragment(for: location)!
        let origin = controller.textView.textContainerOrigin
        return NSPoint(x: origin.x + 20, y: origin.y + fragment.layoutFragmentFrame.midY)
    }

    @Test func theLineOfTheCursorIsLaidOutAgainAtOnce() {
        let (controller, window) = make()
        defer { window.contentView = nil }
        let spot = point(in: controller, ofLine: 1)
        controller.textView.setSelectedRange(NSRange(location: 14, length: 0))
        controller.invalidateLine(NSRange(location: 12, length: 30))
        // the point is still in the second line, not at the end of the document
        let index = controller.textView.characterIndexForInsertion(at: spot)
        #expect(index < 40, "index \(index)")
    }

    @Test func theLayoutIsKeptWhileAClickIsTracked() {
        let (controller, window) = make()
        defer { window.contentView = nil }
        controller.textView.isTrackingMouse = true
        controller.invalidateLine(NSRange(location: 12, length: 30))
        controller.invalidateLine(NSRange(location: 0, length: 12))
        #expect(controller.invalidatedLines.count == 2)
        controller.textView.isTrackingMouse = false
        controller.flushInvalidatedLines()
        #expect(controller.invalidatedLines.isEmpty)
        let index = controller.textView.characterIndexForInsertion(at: point(in: controller, ofLine: 1))
        #expect(index < 40, "index \(index)")
    }
}
#endif
