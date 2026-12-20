#if canImport(AppKit)
import AppKit
import Testing

@testable import EditorKit

/// The cursor over the floating panels of the editor, driven by the events AppKit sends. `NSTextView` sets the
/// I-beam on every mouse move over its whole area; the moves over a panel reach the text view through the
/// hosting view of the panel (it passes them up the responder chain) and through its own tracking area.
@MainActor
@Suite("Cursor over floating panels")
struct EditorCursorTests {
    @MainActor
    private final class Fixture {
        let controller: EditorController
        let window: NSWindow

        init(_ text: String) {
            let session = EditorSession(text: text, clock: ManualClock())
            controller = EditorController(session: session, configuration: EditorConfiguration(), appearance: .light)
            controller.textView.setSelectedRange(NSRange(location: (text as NSString).length, length: 0))
            window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 600, height: 400), styleMask: [.titled], backing: .buffered,
                defer: true)
            window.isReleasedWhenClosed = false
            window.contentView = controller.scrollView
            window.makeFirstResponder(controller.textView)
        }

        var textView: EditorTextView { controller.textView }

        func type(_ text: String) async {
            textView.insertText(text, replacementRange: textView.selectedRange())
            for _ in 0..<3 { await Task.yield() }
        }

        /// A mouse move at a point of the text view, as AppKit sends it.
        func move(at point: NSPoint) -> NSEvent {
            NSEvent.mouseEvent(
                with: .mouseMoved, location: textView.convert(point, to: nil), modifierFlags: [], timestamp: 0,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 0, pressure: 0)!
        }

        /// Delivers a move like AppKit: to the deepest view under the pointer, which passes it on if it wants.
        func deliverMove(at point: NSPoint) {
            let event = move(at: point)
            let target = textView.hitTest(textView.convert(point, to: textView.superview)) ?? textView
            target.mouseMoved(with: event)
        }

        func close() { window.close() }
    }

    @Test("a move over the date picker gives the arrow, also after the text view set the I-beam")
    func datePickerMoveGivesTheArrow() async throws {
        let fixture = Fixture("- [ ] call ")
        defer { fixture.close() }
        await fixture.type("@")
        let panel = try #require(fixture.controller.datePopup)
        let textView = fixture.textView
        let inside = NSPoint(x: panel.frame.midX, y: panel.frame.midY)
        // The move lands on the SwiftUI content of the picker, not on the text view.
        let target = try #require(textView.hitTest(textView.convert(inside, to: textView.superview)))
        #expect(target.isDescendant(of: panel))
        // Several moves in a row: each must end with the arrow, whatever the previous one left.
        for offset in [0.0, 12.0, -20.0] {
            NSCursor.iBeam.set()
            fixture.deliverMove(at: NSPoint(x: inside.x + offset, y: inside.y + offset))
            #expect(NSCursor.current == .arrow)
        }
        // The tracking area of the text view sends the moves to the text view directly.
        NSCursor.iBeam.set()
        textView.mouseMoved(with: fixture.move(at: inside))
        #expect(NSCursor.current == .arrow)
    }

    @Test("the I-beam is left over the text and after the date picker closes")
    func textKeepsTheIBeam() async throws {
        let fixture = Fixture("- [ ] call ")
        defer { fixture.close() }
        await fixture.type("@")
        let panel = try #require(fixture.controller.datePopup)
        let textView = fixture.textView
        let outside = NSPoint(x: 4, y: 4)
        #expect(!panel.frame.contains(outside))
        NSCursor.iBeam.set()
        fixture.deliverMove(at: outside)
        #expect(NSCursor.current == .iBeam)

        let inside = NSPoint(x: panel.frame.midX, y: panel.frame.midY)
        #expect(
            fixture.controller.textView(textView, doCommandBy: #selector(NSResponder.cancelOperation(_:))))
        #expect(fixture.controller.datePopup == nil)
        NSCursor.iBeam.set()
        fixture.deliverMove(at: inside)
        #expect(NSCursor.current == .iBeam)
    }

    @Test("the time field of the date picker keeps its own cursor")
    func timeFieldKeepsItsCursor() async throws {
        let fixture = Fixture("- [ ] call ")
        defer { fixture.close() }
        await fixture.type("@")
        let panel = try #require(fixture.controller.datePopup)
        panel.layoutSubtreeIfNeeded()
        let field = try #require(Self.firstEditableField(in: panel))
        let center = fixture.textView.convert(NSPoint(x: field.bounds.midX, y: field.bounds.midY), from: field)
        NSCursor.iBeam.set()
        fixture.deliverMove(at: center)
        #expect(NSCursor.current == .iBeam)
    }

    @Test("a move over the list of suggestions gives the arrow; a hidden list does not")
    func suggestionListMoveGivesTheArrow() {
        let fixture = Fixture("text")
        defer { fixture.close() }
        let panel = CompletionPopupView(frame: NSRect(x: 100, y: 100, width: 340, height: 120))
        fixture.textView.addSubview(panel)
        NSCursor.iBeam.set()
        fixture.deliverMove(at: NSPoint(x: 150, y: 150))
        #expect(NSCursor.current == .arrow)
        panel.isHidden = true
        NSCursor.iBeam.set()
        fixture.deliverMove(at: NSPoint(x: 150, y: 150))
        #expect(NSCursor.current == .iBeam)
    }

    private static func firstEditableField(in view: NSView) -> NSTextField? {
        for subview in view.subviews {
            if let field = subview as? NSTextField, field.isEditable { return field }
            if let found = firstEditableField(in: subview) { return found }
        }
        return nil
    }
}
#endif
