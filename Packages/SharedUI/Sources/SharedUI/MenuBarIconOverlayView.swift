#if os(macOS)
import AppKit

/// Draws the colored badge over the template image of the menu bar icon (#930); it takes no clicks, they go to the
/// button of the status item it sits in. It covers the whole button, so the badge may stand over the edge of the icon
/// (#1699), and it draws itself, so the place of the badge follows the size the system gives the button.
public final class MenuBarIconOverlayView: NSView {
    private var badge: MenuBarTaskBadge?
    private var icon = NSSize.zero

    override public func hitTest(_ point: NSPoint) -> NSView? { nil }

    override public func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        needsDisplay = true
    }

    override public func draw(_ dirtyRect: NSRect) {
        guard let badge, let context = NSGraphicsContext.current?.cgContext else { return }
        badge.draw(in: context, canvas: bounds.size, icon: icon)
    }

    /// Shows `badge` over the icon of `button` (a box of `icon` in its middle), in the one overlay of the button; `nil`
    /// takes the overlay out of the button. Returns the overlay the button holds, `nil` when none.
    @discardableResult
    public static func show(
        _ badge: MenuBarTaskBadge?, icon: NSSize, in button: NSButton
    ) -> MenuBarIconOverlayView? {
        let overlays = button.subviews.compactMap { $0 as? MenuBarIconOverlayView }
        guard let badge else {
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
            view.autoresizingMask = [.width, .height]
            button.addSubview(view)
        }
        view.frame = button.bounds
        view.badge = badge
        view.icon = icon
        view.needsDisplay = true
        return view
    }
}
#endif
