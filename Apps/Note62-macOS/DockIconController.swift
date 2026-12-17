import AppKit
import Observation
import SharedUI
import ThemeKit

/// Keeps the icon in the Dock in step with the appearance of the app (#695): light or dark according to the mode
/// chosen in the settings, and with "System" according to the system. The variants are the icon of `AppIcon.icon`
/// rendered in both appearances (`DockIconLight`, `DockIconDark` in the asset catalog); the choice itself is
/// `DockIconVariant`. The icon of the bundle stays as it is, so after quitting the Dock shows that one.
@MainActor
final class DockIconController {
    static let shared = DockIconController()

    private var model: AppearanceModel?
    private var applied: DockIconVariant?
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
        guard variant != applied, let image = NSImage(named: variant.imageName) else { return }
        applied = variant
        NSApp.applicationIconImage = image
    }
}
