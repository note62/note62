import Foundation

#if os(macOS)
import AppKit

/// The only way tests put a window "on screen": a transparent borderless window that lies outside every display.
///
/// WebKit lays out and scrolls only for a view in a window that is ordered in, but a test must never show anything
/// to the person who runs it. So the window is ordered in far outside the union of all screens, is fully
/// transparent (`alphaValue` 0, so it stays invisible even if macOS moves it onto a screen anyway), ignores the
/// mouse, never becomes key or main and does not activate the application. Measured with `CGWindowList`:
/// layout, scrolling and timers work in such a window, `requestAnimationFrame` does not (it does not in a window
/// that is merely off the screens either: WebKit counts it as occluded). `OffscreenWindowPolicyTests` forbids every
/// other `orderFront…` and `visibleWindows` checks at run time that no window of the process can be seen.
///
/// Limitation: for WebKit a window with alpha 0 outside the displays is a hidden page. `document.visibilityState`
/// is `hidden` and `requestAnimationFrame` never fires, so a test must not wait for a frame (it could not before
/// either). `OffscreenWindowPolicyTests` pins this down, so a change of WebKit does not go unnoticed.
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

    /// Describes every window of this process that a person could see: on screen, not fully transparent and
    /// overlapping a display. `windows` is the `CGWindowListCopyWindowInfo` result (coordinates with the origin at
    /// the top left of the main display), `screens` the displays in the same coordinates.
    static func visibleWindows(in windows: [[String: Any]], pid: Int, screens: [CGRect]) -> [String] {
        windows.compactMap { info -> String? in
            guard (info[kCGWindowOwnerPID as String] as? Int) == pid,
                (info[kCGWindowIsOnscreen as String] as? Bool) ?? false,
                ((info[kCGWindowAlpha as String] as? Double) ?? 1) > 0,
                let boundsDictionary = info[kCGWindowBounds as String] as? NSDictionary,
                let bounds = CGRect(dictionaryRepresentation: boundsDictionary),
                screens.contains(where: { $0.intersects(bounds) })
            else { return nil }
            return "window \(info[kCGWindowNumber as String] ?? "?") at \(bounds)"
        }
    }

    /// The displays in `CGWindowList` coordinates (`NSScreen` has its origin at the bottom left of the main one,
    /// which is the first of `frames`).
    static func screensForWindowList(frames: [CGRect] = NSScreen.screens.map(\.frame)) -> [CGRect] {
        let height = frames.first?.height ?? 0
        return frames.map { CGRect(x: $0.minX, y: height - $0.maxY, width: $0.width, height: $0.height) }
    }

    /// Windows of this process that are visible on a display right now (empty when the tests keep their promise).
    static func visibleWindows() -> [String] {
        let all = (CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as? [[String: Any]]) ?? []
        return visibleWindows(
            in: all, pid: Int(ProcessInfo.processInfo.processIdentifier), screens: screensForWindowList())
    }

    /// A window with `view` as its content, ordered in outside all displays.
    static func make(containing view: NSView, size: CGSize) -> NSWindow {
        let rect = frame(size: size)
        let window = NonKeyWindow(
            contentRect: rect, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.ignoresMouseEvents = true
        window.hidesOnDeactivate = false
        window.alphaValue = 0
        window.hasShadow = false
        window.sharingType = .none
        window.collectionBehavior = [.transient, .ignoresCycle]
        window.contentView = view
        window.setFrame(rect, display: false)
        window.orderFrontRegardless()
        return window
    }
}

private final class NonKeyWindow: NSWindow {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}
#endif
