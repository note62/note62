// No imports beyond the standard library: the Dock tile plug-in (`Apps/Note62-DockTile`, #934) compiles this file
// on its own, without SharedUI and ThemeKit.

/// Which variant of the app icon the Dock shows (#695): light or dark. Which one the app picks for its mode is
/// `DockIconVariant.variant(mode:system:)`.
public enum DockIconVariant: String, Sendable, CaseIterable {
    case light
    case dark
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

/// The playful icons (#1715, #1721), in the order of the settings: whole pictures without a color and a motif, the same in
/// both appearances. No name may be the name of a color, `DockTileChoice` stores both under one key.
public enum PlayfulIcon: String, Sendable, Codable, CaseIterable, Identifiable {
    case whale
    case octopus
    case crow
    case ermine
    case firefly
    case pushpin
    case paperclip
    case fox
    case owl
    case snail
    case chameleon
    case panda
    case penguin
    case bee

    public var id: String { rawValue }

    /// The part of the names of the images, for example `Whale`.
    public var assetSuffix: String { rawValue.prefix(1).uppercased() + rawValue.dropFirst() }
}

/// The icon the Dock shows while the app runs (#927): a color and a motif, or a playful icon (#1715). The default is
/// the icon of the app (the circle following the mode). The images are in the asset catalog of the Mac app, rendered by
/// `scripts/render-dock-icon-variants.py`.
public struct DockIconStyle: Sendable, Codable, Equatable, Hashable {
    public let color: DockIconColor
    public let motif: IconMotif
    /// The playful icon; the color and the motif are then the default ones, which is what an older version shows.
    public let playful: PlayfulIcon?

    public init(color: DockIconColor = .followMode, motif: IconMotif = .circle) {
        self.color = color
        self.motif = motif
        playful = nil
    }

    public init(playful: PlayfulIcon) {
        color = .followMode
        motif = .circle
        self.playful = playful
    }

    /// An unknown stored color, motif or playful icon (a newer version, a removed variant) falls back to the default.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        if let playful = try? container.decodeIfPresent(PlayfulIcon.self, forKey: .playful) {
            self.init(playful: playful)
            return
        }
        self.init(
            color: (try? container.decodeIfPresent(DockIconColor.self, forKey: .color)) ?? .followMode,
            motif: (try? container.decodeIfPresent(IconMotif.self, forKey: .motif)) ?? .circle)
    }

    /// Whether the image depends on the appearance (only the color that follows the mode).
    public var followsAppearance: Bool { playful == nil && color == .followMode }

    /// The image set for the appearance `variant` (ignored by the colors that do not follow the mode), for example
    /// `DockIconLight`, `DockIconHeartDark`, `DockIconRose`, `DockIconViolet62` or `DockIconWhale`.
    public func imageName(for variant: DockIconVariant) -> String {
        if let playful { return "DockIcon" + playful.assetSuffix }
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
        return names + PlayfulIcon.allCases.map { DockIconStyle(playful: $0).imageName(for: .light) }
    }
}
