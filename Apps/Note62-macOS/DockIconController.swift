import AppKit
import Observation
import SharedUI
import ThemeKit

/// Keeps the icon in the Dock in step with the choice of the user and the appearance of the app (#695, #927): the
/// style chosen in the settings (`DockIconStyle`: a color and a motif), and for the color that follows the mode,
/// light or dark according to the mode chosen in the settings, and with "System" according to the system. The images
/// are in the asset catalog (`DockIconLight`, `DockIconDark`: the icon of `AppIcon.icon` rendered in both
/// appearances; the other variants rendered by `scripts/render-dock-icon-variants.py`). A change counts at once. The
/// icon of the bundle stays as it is, so after quitting the Dock shows that one.
@MainActor
final class DockIconController {
    static let shared = DockIconController()

    private var model: AppearanceModel?
    private var applied: String?
    private var systemObservation: NSKeyValueObservation?

    /// Starts following `model`; a repeated call with the same model does nothing.
    func start(model: AppearanceModel) {
        guard self.model !== model else { return }
        self.model = model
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
        let variant = DockIconVariant.variant(mode: model.settings.mode, system: system)
        let name = model.settings.dockIcon.imageName(for: variant)
        guard name != applied, let image = NSImage(named: name) ?? NSImage(named: variant.imageName) else { return }
        applied = name
        NSApp.applicationIconImage = image
    }
}
