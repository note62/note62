import ThemeKit

extension DockIconStyle {
    /// The cards of the Dock icon on the Appearance page (#928), in the order of the grid, by shape (#950): all
    /// circles, then all hearts, then all 62 numbers. Within a shape the colors keep their order (the icon of the app
    /// first), so the default style is the first card.
    public static var gridOrder: [DockIconStyle] {
        IconMotif.allCases.flatMap { motif in DockIconColor.allCases.map { DockIconStyle(color: $0, motif: motif) } }
    }

    /// The cards of the group Playful (#1715), after the colors and motifs.
    public static var playfulOrder: [DockIconStyle] { PlayfulIcon.allCases.map { DockIconStyle(playful: $0) } }

    /// The image of the card: the one the Dock would show now, so the color that follows the mode shows the light
    /// or the dark icon as the app looks (a forced mode wins over the system).
    public func previewImageName(mode: AppearanceMode, system: Appearance) -> String {
        imageName(for: DockIconVariant.variant(mode: mode, system: system))
    }
}

extension MenuBarIconStyle {
    /// The cards of the menu bar icon on the Appearance page (#950), grouped by shape like the Dock icons: the circle
    /// (in the square, then alone), the heart, the 62.
    public static var gridOrder: [MenuBarIconStyle] {
        [.squareCircle, .circle, .squareHeart, .heart, .squareDigits, .digits]
    }
}

extension AppearanceModel {
    /// The card of the Dock icon that is selected.
    public func isSelected(dockIcon style: DockIconStyle) -> Bool { settings.dockIcon == style }

    /// The card of the menu bar icon that is selected.
    public func isSelected(menuBarIcon style: MenuBarIconStyle) -> Bool { settings.menuBarIcon == style }
}
