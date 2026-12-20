import ThemeKit

extension DockIconStyle {
    /// The cards of the Dock icon on the Appearance page (#928), in the order of the grid: by color (the icon of the
    /// app first), each color with its motifs. The default style is the first card.
    public static var gridOrder: [DockIconStyle] {
        DockIconColor.allCases.flatMap { color in IconMotif.allCases.map { DockIconStyle(color: color, motif: $0) } }
    }

    /// The image of the card: the one the Dock would show now, so the color that follows the mode shows the light
    /// or the dark icon as the app looks (a forced mode wins over the system).
    public func previewImageName(mode: AppearanceMode, system: Appearance) -> String {
        imageName(for: DockIconVariant.variant(mode: mode, system: system))
    }
}

extension AppearanceModel {
    /// The card of the Dock icon that is selected.
    public func isSelected(dockIcon style: DockIconStyle) -> Bool { settings.dockIcon == style }

    /// The card of the menu bar icon that is selected.
    public func isSelected(menuBarIcon style: MenuBarIconStyle) -> Bool { settings.menuBarIcon == style }
}
