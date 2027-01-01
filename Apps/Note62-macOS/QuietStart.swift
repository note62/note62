import AppKit
import ServiceManagement
import SharedUI

/// Carries out the start of the app at login: no window and no activation (docs/09, "Open at Login"). The rules are in
/// `LoginStart`.
@MainActor
final class QuietStart {
    static let shared = QuietStart()

    private var rules = LoginStart()
    private var observers: [NSObjectProtocol] = []
    /// The background opening that is about to start.
    private var openingSoon: Task<Void, Never>?

    /// The app was started at login and has shown no main window yet.
    var isQuiet: Bool { rules.isQuiet }

    func mayAsk(hasWindow: Bool) -> Bool { rules.mayAsk(hasWindow: hasWindow) }

    /// Before the launch ends: the system may restore the windows of the last run before it tells how the app started.
    func prepare() {
        guard observers.isEmpty else { return }
        let center = NotificationCenter.default
        observers = [
            center.addObserver(
                forName: NSApplication.didFinishRestoringWindowsNotification, object: nil, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, self.rules.windowsRestored() else { return }
                    self.closeWindows()
                    self.openVaultSoon()
                }
            },
            center.addObserver(
                forName: NSWindow.didBecomeKeyNotification, object: nil, queue: .main
            ) { [weak self] notification in
                let window = notification.object as? NSWindow
                MainActor.assumeIsolated {
                    if window?.identifier?.rawValue.hasPrefix(WindowID.main) == true { self?.rules.mainWindowShown() }
                }
            },
        ]
    }

    /// In `applicationDidFinishLaunching`, the only place where the event that started the app can be read.
    func launched() {
        if rules.launched(by: NSAppleEventManager.shared().currentAppleEvent) { closeWindows() }
        LoginItem.model.didRead = { LoginItem.keepRelaunch(for: $0) }
        // Asks a service of the system: not while the app is launching.
        Task { LoginItem.model.refresh() }
        guard rules.isQuiet else { return }
        // What a window starts otherwise: the icon in the menu bar with its window and shortcuts works right away.
        let appearance = AppearanceSetup.shared
        WindowAppearanceController.shared.start(model: appearance)
        DockIconController.shared.start(model: appearance)
        MenuBarController.shared.start(appearance: appearance)
        openVaultSoon()
    }

    /// Opens the vault used last in the background, a moment later: a restored window that is being closed must be gone
    /// by then. The system tells when it restored the windows; without that word it is not waited for for ever.
    func openVaultSoon() {
        guard rules.isQuiet else { return }
        openingSoon?.cancel()
        openingSoon = Task { [weak self] in
            try? await Task.sleep(for: .seconds(self?.rules.isSettled == true ? 1 : 5))
            guard !Task.isCancelled, self?.rules.isQuiet == true else { return }
            await BackgroundServices.shared.start()
        }
    }

    func quitsAfterLastWindowClosed(iconEnabled: Bool) -> Bool {
        rules.quitsAfterLastWindowClosed(iconEnabled: iconEnabled)
    }

    /// Closes the restored windows of the app (the window of the status item has no title bar).
    private func closeWindows() {
        for window in NSApp.windows where window.styleMask.contains(.titled) { window.close() }
    }
}

/// The login item of the app, one for the settings and the start.
@MainActor
enum LoginItem {
    static let model = LoginItemModel(service: MainAppLoginItem())
    private static var isRelaunchDisabled = false

    /// After a restart macOS opens again the apps that were running, with their windows and without the mark of a login
    /// item. With the login item on, the app starts only as that one. The two calls of AppKit have to be balanced.
    static func keepRelaunch(for state: LoginItemState) {
        let disables = state == .on
        guard disables != isRelaunchDisabled else { return }
        isRelaunchDisabled = disables
        if disables { NSApp.disableRelaunchOnLogin() } else { NSApp.enableRelaunchOnLogin() }
    }
}

private struct MainAppLoginItem: LoginItemService {
    var state: LoginItemState {
        switch SMAppService.mainApp.status {
        case .enabled: .on
        case .requiresApproval: .requiresApproval
        case .notRegistered, .notFound: .off
        @unknown default: .off
        }
    }

    func register() throws { try SMAppService.mainApp.register() }
    func unregister() throws { try SMAppService.mainApp.unregister() }
    func openSettings() { SMAppService.openSystemSettingsLoginItems() }
}
