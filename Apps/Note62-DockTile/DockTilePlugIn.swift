import AppKit

/// The Dock tile plug-in of Note62 (#934): keeps the Dock icon the user chose (`DockIconStyle`) after the app quit.
/// The Dock loads it for the app kept in the Dock (the key `NSDockTilePlugIn` in the Info.plist of the app), also
/// while the app is not running. The plug-in reads the choice the app stored in its own preferences domain
/// (`DockTileChoice`) through CFPreferences with the bundle identifier of the app, which also reaches the container
/// of the sandboxed build, and shows the image set of the choice from the asset catalog of the app. The default
/// style leaves the tile empty, so the Dock shows the icon of the bundle. The plug-in never changes the bundle
/// (the app does, `BundleIconKeeper`).
///
/// The Dock calls it on the main thread, like any AppKit object.
@MainActor
@objc(Note62DockTilePlugIn)
final class DockTilePlugIn: NSObject, @preconcurrency NSDockTilePlugIn {
    private var dockTile: NSDockTile?
    private var observers: [(center: DistributedNotificationCenter, token: any NSObjectProtocol)] = []

    /// The app that contains the plug-in: `<app>/Contents/PlugIns/<plug-in>.docktileplugin`.
    private lazy var appBundle: Bundle? = {
        let url = Bundle(for: DockTilePlugIn.self).bundleURL
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        return Bundle(url: url)
    }()

    func setDockTile(_ dockTile: NSDockTile?) {
        self.dockTile = dockTile
        if dockTile == nil {
            stopObserving()
        } else {
            startObserving()
            update()
        }
    }

    private func startObserving() {
        guard observers.isEmpty, let appID = appBundle?.bundleIdentifier else { return }
        let center = DistributedNotificationCenter.default()
        let changed = center.addObserver(
            forName: Notification.Name(DockTileChoice.changedNotification), object: appID, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.update() }
        }
        // The color that follows the mode in the mode "System" follows the appearance of the system.
        let system = center.addObserver(
            forName: Notification.Name("AppleInterfaceThemeChangedNotification"), object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.update() }
        }
        observers = [(center, changed), (center, system)]
    }

    private func stopObserving() {
        for observer in observers { observer.center.removeObserver(observer.token) }
        observers = []
    }

    private func update() {
        guard let dockTile, let appBundle, let appID = appBundle.bundleIdentifier else { return }
        let domain = appID as CFString
        CFPreferencesAppSynchronize(domain)
        let choice = DockTileChoice(read: { CFPreferencesCopyAppValue($0 as CFString, domain) })
        let image = choice.imageName(systemIsDark: Self.systemIsDark).flatMap { appBundle.image(forResource: $0) }
        if let image {
            let view = NSImageView(frame: NSRect(origin: .zero, size: dockTile.size))
            view.image = image
            view.imageScaling = .scaleProportionallyUpOrDown
            dockTile.contentView = view
        } else {
            dockTile.contentView = nil
        }
        dockTile.display()
    }

    /// Whether the system is in the dark appearance (the global preference `AppleInterfaceStyle`).
    private static var systemIsDark: Bool {
        CFPreferencesAppSynchronize(kCFPreferencesAnyApplication)
        let style = CFPreferencesCopyAppValue("AppleInterfaceStyle" as CFString, kCFPreferencesAnyApplication)
        return (style as? String) == "Dark"
    }
}
