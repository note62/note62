import SwiftUI
import ThemeKit

/// The few colors and the font of the Share window, taken from the tokens of the built-in Note62 theme in the
/// appearance of the system (the High Contrast theme while "Increase contrast" is on, as in the app). The extension
/// does not depend on `SharedUI` (its `ThemePalette` pulls in nearly the whole app, #869), so the window keeps the
/// look of the app without it.
struct SharePalette {
    let background: Color
    let text: Color
    let muted: Color
    let accent: Color
    /// The track of a segmented control, as in the palette of the app.
    var control: Color { text.opacity(0.08) }
    /// The colors of the flat buttons of the app.
    let buttons: AppButtonColors
    /// A rounded rectangle on the scale of the theme (docs/14).
    func rect(_ standard: CGFloat) -> RoundedRectangle { buttons.corners.rect(standard) }
    private let uiFont: String

    init(_ scheme: ColorScheme, _ contrast: ColorSchemeContrast) {
        let appearance: Appearance = scheme == .dark ? .dark : .light
        let theme = contrast == .increased ? Theme.highContrast : Theme.note62
        let tokens =
            theme.resolved(appearance) ?? theme.resolved(.light)
            ?? { preconditionFailure("The built-in theme has no light appearance") }()
        background = tokens[.background].color
        text = tokens[.text].color
        muted = tokens[.textMuted].color
        accent = tokens[.accent].color
        uiFont = theme.fonts.ui
        buttons = AppButtonColors(tokens: tokens)
    }

    /// The font of the window at `size`: the one the theme names, otherwise the system font.
    func font(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        switch uiFont {
        case "system-mono": .system(size: size, weight: weight, design: .monospaced)
        case "system-serif": .system(size: size, weight: weight, design: .serif)
        default: .system(size: size, weight: weight)
        }
    }
}
