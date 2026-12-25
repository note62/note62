#if os(macOS)
import AppKit

/// Gives the windows of the app the appearance of the mode chosen in the settings (#971).
public enum WindowAppearance {
    /// Sets `appearance` on every window of `windows` and on its sheets. The window of the status item is never
    /// touched: its appearance follows the menu bar, and so does the icon in it (#1283).
    @MainActor
    public static func set(_ appearance: NSAppearance?, on windows: [NSWindow], statusWindow: NSWindow?) {
        for window in windows where window !== statusWindow {
            for target in [window] + window.sheets where target.appearance?.name != appearance?.name {
                target.appearance = appearance
            }
        }
    }
}
#endif
