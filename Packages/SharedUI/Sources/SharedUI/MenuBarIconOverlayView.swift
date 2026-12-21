#if os(macOS)
import AppKit

/// Holds the colored badge over the template image of the menu bar icon (#930); it takes no clicks, they go to the
/// button of the status item it sits in.
public final class MenuBarIconOverlayView: NSImageView {
    override public func hitTest(_ point: NSPoint) -> NSView? { nil }
}
#endif
