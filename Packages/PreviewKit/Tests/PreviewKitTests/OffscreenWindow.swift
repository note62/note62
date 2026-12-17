import Foundation

#if os(macOS)
import AppKit

/// The only way tests put a window "on screen": a borderless window that lies outside every display.
///
/// WebKit lays out, scrolls and runs `requestAnimationFrame` only for a view in a window that is ordered in, but a
/// test must never show anything to the person who runs it. So the window is ordered in far outside the union of
/// all screens (a borderless window is not moved back onto a screen), ignores the mouse, never becomes key or main
/// and does not activate the application. `OffscreenWindowPolicyTests` forbids every other `orderFront…`.
@MainActor
enum OffscreenWindow {
    /// The frame of a window of `size` that touches no screen, whatever the arrangement of displays.
    static func frame(size: CGSize, screens: [CGRect] = NSScreen.screens.map(\.frame)) -> CGRect {
        let union = screens.reduce(CGRect.null) { $0.union($1) }
        let left = union.isNull ? 0 : union.minX
        let bottom = union.isNull ? 0 : union.minY
        return CGRect(
            x: left - size.width - 10_000, y: bottom - size.height - 10_000, width: size.width, height: size.height)
    }

    /// A window with `view` as its content, ordered in outside all displays.
    static func make(containing view: NSView, size: CGSize) -> NSWindow {
        let window = NonKeyWindow(
            contentRect: frame(size: size), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.ignoresMouseEvents = true
        window.hidesOnDeactivate = false
        window.collectionBehavior = [.stationary, .ignoresCycle, .transient]
        window.contentView = view
        window.setFrame(frame(size: size), display: false)
        window.orderFrontRegardless()
        return window
    }
}

private final class NonKeyWindow: NSWindow {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}
#endif
