import Observation
import SwiftUI
import ThemeKit

/// The icon of the iPhone and iPad app (#1314) is one of the styles of the Dock icon of the Mac. The names are the
/// ones of the asset catalog of the iOS app, rendered by `scripts/render-dock-icon-variants.py --ios`.
extension DockIconStyle {
    /// The part of the names for the style: empty for the default one.
    private var assetSuffix: String {
        if let playful { return playful.assetSuffix }
        let color = color == .followMode ? "" : color.rawValue.prefix(1).uppercased() + color.rawValue.dropFirst()
        let motif =
            switch motif {
            case .circle: ""
            case .heart: "Heart"
            case .digits: "62"
            }
        return color + motif
    }

    /// The app icon set of the style.
    public var appIconSetName: String { "AppIcon" + assetSuffix }

    /// The name the system knows the icon by; `nil` for the default style, the primary icon of the app.
    public var alternateIconName: String? { self == DockIconStyle() ? nil : appIconSetName }

    /// The image set of the card in Settings: an app icon set cannot be loaded as an image.
    public var iconPreviewName: String { "IconPreview" + assetSuffix }

    /// The style of the icon the system shows. A name the app does not know counts as the default.
    public init(alternateIconName: String?) {
        let styles = Self.gridOrder + Self.playfulOrder
        self = styles.first { $0.alternateIconName == alternateIconName } ?? DockIconStyle()
    }
}

extension DockIconColor {
    public var title: LocalizedStringKey {
        switch self {
        case .followMode: "Follow Mode"
        case .rose: "Rose"
        case .amber: "Amber"
        case .graphite: "Graphite Icon"
        case .midnight: "Midnight"
        case .emerald: "Emerald"
        case .violet: "Violet"
        }
    }
}

extension IconMotif {
    public var title: LocalizedStringKey {
        switch self {
        case .circle: "Circle"
        case .heart: "Heart"
        case .digits: "Digits 62"
        }
    }
}

extension PlayfulIcon {
    public var title: LocalizedStringKey {
        switch self {
        case .whale: "Whale with a pen nib"
        case .octopus: "Octopus with a pencil"
        case .crow: "Crow with a star"
        case .ermine: "Ermine with a pencil"
        case .firefly: "Firefly"
        case .pushpin: "Blue pushpin"
        case .paperclip: "Heart-shaped paperclip"
        case .fox: "Fox with a book"
        case .owl: "Owl with a book"
        case .snail: "Snail"
        case .chameleon: "Chameleon on a pencil"
        case .panda: "Panda with a note"
        case .penguin: "Penguin with a fountain pen"
        case .bee: "Bee with a pencil tip"
        }
    }
}

extension DockIconStyle {
    /// The name of the card in Settings, for VoiceOver and the help tag.
    public var title: Text {
        if let playful { return Text(playful.title) }
        return Text("\(Text(color.title)), \(Text(motif.title))")
    }
}

/// The part of `UIApplication` that changes the icon of the app, so tests can stand in for it.
@MainActor
public protocol AppIconSystem {
    var supportsAlternateIcons: Bool { get }
    var alternateIconName: String? { get }
    func setAlternateIconName(_ alternateIconName: String?) async throws
}

/// The choice of the icon of the app. The system keeps it (for this device only), so the selection is always read from
/// there and nothing is stored by the app.
@MainActor @Observable
public final class AppIconModel {
    @ObservationIgnored private let system: any AppIconSystem
    public private(set) var selected: DockIconStyle
    /// The system refused the last change; the view says so.
    public var changeFailed = false
    private var isChanging = false

    public init(system: any AppIconSystem) {
        self.system = system
        selected = DockIconStyle(alternateIconName: system.alternateIconName)
    }

    public var isAvailable: Bool { system.supportsAlternateIcons }

    public func refresh() {
        selected = DockIconStyle(alternateIconName: system.alternateIconName)
    }

    public func choose(_ style: DockIconStyle) async {
        guard !isChanging, system.alternateIconName != style.alternateIconName else { return }
        isChanging = true
        defer { isChanging = false }
        do {
            try await system.setAlternateIconName(style.alternateIconName)
        } catch {
            changeFailed = true
        }
        refresh()
    }
}
