#if os(macOS)
import AppKit
import SwiftUI

/// The Settings window is an ordinary window of macOS (docs/09, #896): the system title in the middle of its title
/// bar, the content below the bar (no `fullSizeContentView`), no toolbar. The bar has the background colour of the
/// theme: it is transparent and the window is painted in that colour; over the list on the left it shows the colour
/// of the list (`settingsColumn`). It can be resized down to a minimum, the green button is off.
public enum SettingsWindowStyle {
    /// Writes what differs (and only that: the app calls this again whenever the scene changes the window).
    @MainActor
    public static func apply(to window: NSWindow, title: String, background: NSColor, minSize: NSSize) {
        if window.title != title { window.title = title }
        if window.titleVisibility != .visible { window.titleVisibility = .visible }
        if !window.titlebarAppearsTransparent { window.titlebarAppearsTransparent = true }
        if window.styleMask.contains(.fullSizeContentView) { window.styleMask.remove(.fullSizeContentView) }
        if !window.styleMask.contains(.resizable) { window.styleMask.insert(.resizable) }
        if window.toolbar != nil { window.toolbar = nil }
        if window.backgroundColor != background { window.backgroundColor = background }
        let maximum = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        if window.contentMinSize != minSize { window.contentMinSize = minSize }
        if window.contentMaxSize != maximum { window.contentMaxSize = maximum }
        // Zoom would stretch the window over the screen: the green button stays off.
        window.standardWindowButton(.zoomButton)?.isEnabled = false
    }
}
#endif
