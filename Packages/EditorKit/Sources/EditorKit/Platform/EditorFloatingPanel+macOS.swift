#if canImport(AppKit)
import AppKit

/// A panel that floats over the text as a subview of the text view (the date picker, the list of suggestions).
/// `NSTextView` sets the I-beam cursor for its whole area, subviews included, so the panels ask for the arrow.
@MainActor
protocol EditorFloatingPanel: NSView {}

extension EditorFloatingPanel {
    /// The arrow over the whole panel, also over what the panel hosts.
    func addArrowCursorRect() {
        addCursorRect(bounds, cursor: .arrow)
    }
}

extension EditorTextView {
    /// The floating panel under a point of the text view, if there is one.
    func floatingPanel(at point: NSPoint) -> (any EditorFloatingPanel)? {
        subviews.reversed().lazy.compactMap { $0 as? any EditorFloatingPanel }
            .first { !$0.isHidden && $0.frame.contains(point) }
    }

    /// Sets the cursor when the mouse is over a floating panel and returns `true`; returns `false` over the text
    /// (AppKit decides). `NSTextView` sets the I-beam on every `mouseMoved` and `cursorUpdate` for its whole
    /// area, and the moves over a panel reach it too (its own tracking area, and the hosting view of the panel
    /// passes its moves up the responder chain), so both come here first. A text field in the panel keeps its
    /// own cursor (the I-beam of its cursor rectangle).
    func setPanelCursor(for event: NSEvent) -> Bool {
        let point = convert(event.locationInWindow, from: nil)
        guard let panel = floatingPanel(at: point) else { return false }
        if !isTextInput(panel.hitTest(point), in: panel) { NSCursor.arrow.set() }
        return true
    }

    /// True for a text field of the panel (or the field editor in it), where the I-beam belongs.
    private func isTextInput(_ view: NSView?, in panel: NSView) -> Bool {
        var current = view
        while let candidate = current, candidate !== panel {
            if candidate is NSText { return true }
            if let field = candidate as? NSTextField, field.isEditable { return true }
            current = candidate.superview
        }
        return false
    }
}
#endif
