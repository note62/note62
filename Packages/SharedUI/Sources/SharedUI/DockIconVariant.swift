import ThemeKit

/// Which variant of the app icon the Dock shows (#695). It follows the appearance of the app, not only the one of
/// the system: a forced light or dark mode wins, "System" follows the system.
public enum DockIconVariant: String, Sendable, CaseIterable {
    case light
    case dark

    /// The variant for the mode of the app while the system is in `system` appearance.
    public static func variant(mode: AppearanceMode, system: Appearance) -> DockIconVariant {
        (mode.forced ?? system) == .dark ? .dark : .light
    }

    /// The image set in the asset catalog of the Mac app (`DockIconLight`, `DockIconDark`): the icon of
    /// `AppIcon.icon` rendered in that appearance.
    public var imageName: String {
        switch self {
        case .light: "DockIconLight"
        case .dark: "DockIconDark"
        }
    }
}
