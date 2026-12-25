import AppKit
import Observation
import SharedUI
import ThemeKit

/// Keeps the icon in the Dock in step with the choice of the user and the appearance of the app (#695, #927): the
/// style chosen in the settings (`DockIconStyle`: a color and a motif), and for the color that follows the mode,
/// light or dark according to the mode chosen in the settings, and with "System" according to the system. The images
/// are in the asset catalog (`DockIconLight`, `DockIconDark`: the icon of `AppIcon.icon` rendered in both
/// appearances; the other variants rendered by `scripts/render-dock-icon-variants.py`). A change counts at once.
/// Stage Manager and Finder show the icon of the bundle, so a chosen style is also put on the app itself
/// (`BundleIconKeeper`, #1238), which the Dock keeps showing after the app quit.
@MainActor
final class DockIconController {
    static let shared = DockIconController()

    private var model: AppearanceModel?
    private var applied: String?
    private var systemObservation: NSKeyValueObservation?
    private let bundleIcon = BundleIconKeeper(bundlePath: Bundle.main.bundlePath) { NSImage(named: $0) }

    /// Starts following `model`; a repeated call with the same model does nothing.
    func start(model: AppearanceModel) {
        guard self.model !== model else { return }
        self.model = model
        removeDockTileLeftovers()
        // The windows set their own scheme (`preferredColorScheme`), `NSApp.appearance` stays the system one.
        systemObservation = NSApp.observe(\.effectiveAppearance) { [weak self] _, _ in
            Task { @MainActor in self?.update() }
        }
        update()
        track()
    }

    private func track() {
        guard let model else { return }
        withObservationTracking {
            _ = model.settings.mode
            _ = model.settings.dockIcon
        } onChange: { [weak self] in
            Task { @MainActor in
                self?.update()
                self?.track()
            }
        }
    }

    private func update() {
        guard let model else { return }
        let system: Appearance =
            NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? .dark : .light
        // Not in a development build: an icon on the built product makes the next code signing fail.
        #if !DEBUG
        bundleIcon.apply(model.settings.dockIcon.bundleImageName(mode: model.settings.mode, system: system))
        #endif
        let variant = DockIconVariant.variant(mode: model.settings.mode, system: system)
        let name = model.settings.dockIcon.imageName(for: variant)
        guard name != applied, let image = NSImage(named: name) ?? NSImage(named: variant.imageName) else { return }
        applied = name
        NSApp.applicationIconImage = image
    }

    /// Removes what the Dock tile plug-in of older versions stored (#1277) and tells a plug-in that the Dock still
    /// has loaded, so that it lets go of the tile.
    private func removeDockTileLeftovers() {
        guard DockTileLeftovers.remove(from: .standard) else { return }
        CFPreferencesAppSynchronize(kCFPreferencesCurrentApplication)
        DistributedNotificationCenter.default().postNotificationName(
            Notification.Name(DockTileLeftovers.changedNotification), object: Bundle.main.bundleIdentifier,
            userInfo: nil, deliverImmediately: true)
    }
}
