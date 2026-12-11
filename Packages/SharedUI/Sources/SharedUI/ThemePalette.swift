import SwiftUI
import ThemeKit

/// The colors of the screen around the editor (lists, bars, chips), taken from the tokens of the active theme
/// (docs/14), so that the app follows the theme, the accent and the dark appearance. The values of the default
/// theme are the ones of the design (docs/09, `docs/design/hlavni-okno.html`).
public struct ThemePalette: Equatable, Sendable {
    /// The editor and the content area.
    public var background: Color
    /// Bars and the folder list.
    public var chrome: Color
    public var border: Color
    public var text: Color
    public var muted: Color
    /// Markers and chevrons.
    public var faint: Color
    public var accent: Color
    /// Background of the selected row and of chips.
    public var accentSoft: Color
    /// Text on ``accentSoft``.
    public var accentText: Color

    public init(_ active: ActiveTheme) {
        let tokens =
            active.theme.resolved(active.appearance, accent: active.accent)
            ?? Theme.note62.resolved(.light, accent: active.accent) ?? Self.fallbackTokens
        background = tokens[.background].color
        chrome = tokens[.chrome].color
        border = tokens[.border].color
        text = tokens[.text].color
        muted = tokens[.textMuted].color
        faint = tokens[.syntaxMarker].color
        accent = tokens[.accent].color
        accentSoft = tokens[.dateBG].color
        accentText = tokens[.dateFG].color
    }

    private static var fallbackTokens: ResolvedTokens {
        Theme.note62.resolved(.light) ?? { preconditionFailure("The built-in theme has no light appearance") }()
    }
}

extension EnvironmentValues {
    @Entry public var themePalette = ThemePalette(
        ActiveTheme(theme: .note62, appearance: .light, accent: nil, options: [:]))
}
