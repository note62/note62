#if os(macOS)
import AppKit

/// Holds the colored badge over the template image of the menu bar icon (#930); it takes no clicks, they go to the
/// button of the status item it sits in.
public final class MenuBarIconOverlayView: NSImageView {
    override public func hitTest(_ point: NSPoint) -> NSView? { nil }

    /// Shows `image` (the badge) centered over the icon of `button` in a box of `size`, in the one overlay of the
    /// button; `nil` takes the overlay out of the button. Returns the overlay the button holds, `nil` when none.
    @discardableResult
    public static func show(_ image: NSImage?, size: NSSize, in button: NSButton) -> MenuBarIconOverlayView? {
        let overlays = button.subviews.compactMap { $0 as? MenuBarIconOverlayView }
        guard let image else {
            // Not only hidden: while the button holds the overlay, the icon follows a change of the bar between dark
            // and light later than the system icons (#1069).
            overlays.forEach { $0.removeFromSuperview() }
            return nil
        }
        let view: MenuBarIconOverlayView
        if let existing = overlays.first {
            view = existing
        } else {
            view = MenuBarIconOverlayView()
            view.autoresizingMask = [.minXMargin, .maxXMargin, .minYMargin, .maxYMargin]
            button.addSubview(view)
        }
        view.frame = NSRect(
            x: (button.bounds.width - size.width) / 2, y: (button.bounds.height - size.height) / 2,
            width: size.width, height: size.height)
        view.image = image
        view.isHidden = false
        return view
    }
}
#endif
