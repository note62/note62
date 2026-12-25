import ThemeKit

/// The variant of the Dock icon follows the appearance of the app, not only the one of the system (#695): a forced
/// light or dark mode wins, "System" follows the system.
extension DockIconVariant {
    /// The variant for the mode of the app while the system is in `system` appearance.
    public static func variant(mode: AppearanceMode, system: Appearance) -> DockIconVariant {
        (mode.forced ?? system) == .dark ? .dark : .light
    }

    /// The image set in the asset catalog of the Mac app (`DockIconLight`, `DockIconDark`): the icon of
    /// `AppIcon.icon` rendered in that appearance.
    public var imageName: String { DockIconStyle().imageName(for: self) }
}

extension DockIconStyle {
    /// The image set put on the app itself for Stage Manager and Finder (#1238), or `nil` for the default style: the
    /// app then keeps the icon of its bundle, which follows the system by itself.
    public func bundleImageName(mode: AppearanceMode, system: Appearance) -> String? {
        guard self != DockIconStyle() else { return nil }
        return imageName(for: DockIconVariant.variant(mode: mode, system: system))
    }
}

/// The mark of the app in the menu bar (#927): the rounded square of the icon with the motif cut out of it, or the
/// motif alone at the size of the whole icon. Always a template image. The default is the square with the circle.
public enum MenuBarIconStyle: String, Sendable, Codable, CaseIterable, Identifiable {
    case squareCircle
    case squareHeart
    case squareDigits
    case circle
    case heart
    case digits

    public var id: String { rawValue }

    public var motif: IconMotif {
        switch self {
        case .squareCircle, .circle: .circle
        case .squareHeart, .heart: .heart
        case .squareDigits, .digits: .digits
        }
    }

    /// The motif is cut out of the rounded square (otherwise it is drawn alone).
    public var inSquare: Bool {
        switch self {
        case .squareCircle, .squareHeart, .squareDigits: true
        case .circle, .heart, .digits: false
        }
    }
}
