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
    public var imageName: String { DockIconStyle().imageName(for: self) }
}

/// What sits in the middle of the tile of the icon (#927): the circle of the icon, a heart, or the digits 62 of the
/// wordmark. The Dock and the menu bar use the same motifs.
public enum IconMotif: String, Sendable, Codable, CaseIterable, Identifiable {
    case circle
    case heart
    case digits

    public var id: String { rawValue }
}

/// The colors of the Dock icon (#927). `followMode` is the icon of the app: a white tile in the light appearance and
/// a dark one in the dark appearance; the other colors are the same in both.
public enum DockIconColor: String, Sendable, Codable, CaseIterable, Identifiable {
    case followMode
    case rose
    case amber
    case graphite
    case midnight
    case emerald
    case violet

    public var id: String { rawValue }
}

/// The icon the Dock shows while the app runs (#927): a color and a motif. The default is the icon of the app (the
/// circle following the mode). The images are in the asset catalog of the Mac app, rendered by
/// `scripts/render-dock-icon-variants.py`.
public struct DockIconStyle: Sendable, Codable, Equatable, Hashable {
    public var color: DockIconColor = .followMode
    public var motif: IconMotif = .circle

    public init(color: DockIconColor = .followMode, motif: IconMotif = .circle) {
        self.color = color
        self.motif = motif
    }

    /// An unknown stored color or motif (a newer version, a removed variant) falls back to the default one.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        color = (try? container.decodeIfPresent(DockIconColor.self, forKey: .color)) ?? .followMode
        motif = (try? container.decodeIfPresent(IconMotif.self, forKey: .motif)) ?? .circle
    }

    /// Whether the image depends on the appearance (only the color that follows the mode).
    public var followsAppearance: Bool { color == .followMode }

    /// The image set for the appearance `variant` (ignored by the colors that do not follow the mode), for example
    /// `DockIconLight`, `DockIconHeartDark`, `DockIconRose` or `DockIconViolet62`.
    public func imageName(for variant: DockIconVariant) -> String {
        let motifName =
            switch motif {
            case .circle: ""
            case .heart: "Heart"
            case .digits: "62"
            }
        guard color != .followMode else {
            return "DockIcon" + motifName + (variant == .dark ? "Dark" : "Light")
        }
        return "DockIcon" + color.rawValue.prefix(1).uppercased() + color.rawValue.dropFirst() + motifName
    }

    /// Every image set the styles use, each once.
    public static var allImageNames: [String] {
        var names: [String] = []
        for color in DockIconColor.allCases {
            for motif in IconMotif.allCases {
                for variant in DockIconVariant.allCases {
                    let name = DockIconStyle(color: color, motif: motif).imageName(for: variant)
                    if !names.contains(name) { names.append(name) }
                }
            }
        }
        return names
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
