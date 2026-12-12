import SharedUI
import SwiftUI
import ThemeKit

/// Changes the size of the text (the setting of the Editor pane) for the menu and for the shortcuts that work on
/// any keyboard layout (`TextSizeShortcut`).
@MainActor
enum TextSizeControl {
    /// One monitor for all windows: with one per window a key press would be handled once for each of them.
    static let monitor = TextSizeShortcutMonitor()

    /// Starts handling the keys (once).
    static func startMonitoring() {
        monitor.start { action in
            apply(action)
            return true
        }
    }

    static func apply(_ action: TextSizeShortcut) {
        let defaults = UserDefaults.standard
        let stored = defaults.object(forKey: EditorSetting.fontSizeKey) as? Double ?? TextSize.default
        let current = TextSize.clamped(stored)
        let next: Double
        switch action {
        case .increase: next = TextSize.clamped(current + 1)
        case .decrease: next = TextSize.clamped(current - 1)
        case .reset: next = TextSize.default
        }
        if next != current { defaults.set(next, forKey: EditorSetting.fontSizeKey) }
    }
}
