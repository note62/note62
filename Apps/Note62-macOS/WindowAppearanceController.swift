import AppKit
import Observation
import SharedUI
import ThemeKit

/// Keeps the appearance of every window of the app (the main windows, Settings, sheets, panels) in step with the mode
/// chosen in the settings at once (#971). `preferredColorScheme` alone moves the window appearance only on the next
/// update of the scene: after a change of the mode the windows showed a mix of the old and the new appearance (a dark
/// sidebar next to a light page) until the app was activated again, and a sheet, which lies outside the scene of its
/// window, kept the appearance of the system, so its AppKit controls (the checkbox) and plain texts were drawn for
/// the other appearance than the panel. The palette follows the same mode (`AppearanceModel.active(system:)`), so
/// the appearance of a window and its palette are the same. `NSApp.appearance` stays the system one on purpose
/// (`DockIconController`).
@MainActor
final class WindowAppearanceController {
    static let shared = WindowAppearanceController()

    /// The marker of a window that has an appearance of its own (the About window is always dark).
    static let fixedAppearanceWindow = NSUserInterfaceItemIdentifier("note62.fixedAppearance")

    private var model: AppearanceModel?
    private var observers: [NSObjectProtocol] = []

    /// Starts following `model`; a repeated call with the same model does nothing.
    func start(model: AppearanceModel) {
        guard self.model !== model else { return }
        self.model = model
        let center = NotificationCenter.default
        // A window that appears later (a sheet, a panel, a new window) gets the appearance when it becomes key.
        let names: [Notification.Name] = [
            NSWindow.didBecomeKeyNotification, NSWindow.didBecomeMainNotification,
            NSWindow.willBeginSheetNotification, NSApplication.didBecomeActiveNotification,
        ]
        observers = names.map { name in
            center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.apply() }
            }
        }
        apply()
        track()
    }

    private func track() {
        guard let model else { return }
        withObservationTracking {
            _ = model.settings.mode
        } onChange: { [weak self] in
            Task { @MainActor in
                self?.apply()
                self?.track()
            }
        }
    }

    /// Sets the appearance of the mode on every window that does not have one of its own.
    func apply() {
        guard let model else { return }
        let appearance = Self.appearance(for: model.settings.mode)
        for window in NSApp.windows where window.identifier != Self.fixedAppearanceWindow {
            for target in [window] + window.sheets where target.appearance?.name != appearance?.name {
                target.appearance = appearance
            }
        }
    }

    /// The window appearance of a mode: `nil` follows the system.
    static func appearance(for mode: AppearanceMode) -> NSAppearance? {
        switch mode.forced {
        case .dark?: NSAppearance(named: .darkAqua)
        case .light?: NSAppearance(named: .aqua)
        case nil: nil
        }
    }
}
