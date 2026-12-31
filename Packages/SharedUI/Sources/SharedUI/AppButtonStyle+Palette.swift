import SwiftUI
import ThemeKit

extension AppButtonColors {
    /// The colors of the buttons from the palette of the window.
    public init(_ palette: ThemePalette) {
        let prominent = palette.prominent
        self.init(
            text: palette.text, muted: palette.muted, accent: palette.accent, accentText: palette.accentText,
            accentSoft: palette.accentSoft, border: palette.border, hover: palette.hover,
            accentFill: prominent?.fill ?? palette.accentFill, onAccentFill: prominent?.label ?? palette.onAccentFill,
            soft: palette.style.button == .soft ? palette.softButton : nil, corners: palette.style.corners,
            font: { palette.font($0, $1) })
    }
}

extension AppButtonStyle {
    /// The one style of the buttons of the app (`ThemeKit`), in the colors of the palette of the window.
    public init(_ kind: Kind = .secondary, palette: ThemePalette, isRoomy: Bool = false) {
        self.init(kind, colors: AppButtonColors(palette), isRoomy: isRoomy)
    }
}
