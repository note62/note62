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

    /// The cursor for a point of the text view: the arrow over a floating panel, the I-beam over the text.
    func cursor(at point: NSPoint) -> NSCursor {
        floatingPanel(at: point) == nil ? .iBeam : .arrow
    }

    /// Sets the arrow when the mouse is over a floating panel; returns `false` over the text (AppKit decides).
    func setPanelCursor(for event: NSEvent) -> Bool {
        guard floatingPanel(at: convert(event.locationInWindow, from: nil)) != nil else { return false }
        NSCursor.arrow.set()
        return true
    }
}
#endif
