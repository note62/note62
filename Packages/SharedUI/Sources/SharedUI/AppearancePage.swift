import Foundation
import ThemeKit

/// The colors of the small window drawn on a card of the Appearance settings (#928): the bar of icons (`rail`), the
/// sidebar, the page with a few lines of text and the accent. All of them come from the tokens of the theme.
public struct ThemePreviewColors: Sendable, Equatable {
    public var rail: RGBA
    public var sidebar: RGBA
    /// The bottom of the gradient of the rail and of the sidebar, `nil` for a flat one (`sidebar.bgEnd`).
    public var railBottom: RGBA?
    public var sidebarBottom: RGBA?
    /// The marks on the bar of icons: the active one and the others.
    public var railActive: RGBA
    public var railIcon: RGBA
    public var background: RGBA
    public var accent: RGBA
    public var text: RGBA
    public var muted: RGBA
    public var border: RGBA
    /// The theme does not define the appearance: the colors are the ones of the default theme (Note62).
    public var isFallback: Bool

    /// The colors of `theme` in `appearance`; a theme without that appearance shows the default look.
    public init(theme: Theme, appearance: Appearance) {
        let own = theme.resolved(appearance)
        isFallback = own == nil
        guard let tokens = own ?? Theme.note62.resolved(appearance) else {
            // Note62 defines both appearances; this only keeps the type total.
            let light = appearance == .light
            let paper =
                light ? RGBA(red8: 0xFF, green8: 0xFF, blue8: 0xFF) : RGBA(red8: 0x1E, green8: 0x1E, blue8: 0x1E)
            let ink = light ? RGBA(red8: 0x1F, green8: 0x23, blue8: 0x28) : RGBA(red8: 0xE6, green8: 0xE6, blue8: 0xE6)
            (rail, sidebar, background, text, muted, border) = (paper, paper, paper, ink, ink, ink)
            accent = RGBA(red8: 0x1F, green8: 0x6F, blue8: 0xEB)
            (railActive, railIcon) = (accent, ink.withAlpha(0.6))
            return
        }
        rail = tokens.composedBackground(of: .rail)
        sidebar = tokens.composedBackground(of: .sidebar)
        railBottom = tokens.gradientColors(of: .rail)?.bottom
        sidebarBottom = tokens.gradientColors(of: .sidebar)?.bottom
        background = tokens[.background].withAlpha(1)
        accent = tokens[.accent]
        text = tokens[.text]
        muted = tokens[.textMuted]
        border = tokens[.border]
        // A ribbon with a color of its own has its own marks too: the accent of the page need not show on it.
        let ownRibbon = theme.defines(.railBG, in: appearance)
        railActive = ownRibbon ? tokens[.railActiveBG] : accent
        railIcon = (ownRibbon ? tokens[.railIcon] : muted).withAlpha(0.6)
    }
}

/// The ready-made accent colors of the Appearance settings (#928), next to the accent of the theme and a color of
/// the user's own.
public enum AccentPreset: String, CaseIterable, Sendable, Identifiable {
    case blue, purple, pink, red, orange, green, graphite

    public var id: String { rawValue }

    public var color: RGBA {
        switch self {
        case .blue: RGBA(red8: 0x25, green8: 0x63, blue8: 0xEB)
        case .purple: RGBA(red8: 0x7C, green8: 0x3A, blue8: 0xED)
        case .pink: RGBA(red8: 0xDB, green8: 0x27, blue8: 0x77)
        case .red: RGBA(red8: 0xDC, green8: 0x26, blue8: 0x26)
        case .orange: RGBA(red8: 0xEA, green8: 0x58, blue8: 0x0C)
        case .green: RGBA(red8: 0x16, green8: 0xA3, blue8: 0x4A)
        case .graphite: RGBA(red8: 0x6B, green8: 0x72, blue8: 0x80)
        }
    }
}

/// Which circle of the row of accent colors is selected.
public enum AccentChoice: Sendable, Equatable {
    /// No accent of the user: the one of the theme.
    case theme
    case preset(AccentPreset)
    /// A color picked freely, which is none of the presets.
    case custom(RGBA)

    /// The choice that shows `accent` (the stored accent of the user, `nil` for the one of the theme).
    public init(_ accent: RGBA?) {
        guard let accent else {
            self = .theme
            return
        }
        let hex = accent.withAlpha(1).hex
        if let preset = AccentPreset.allCases.first(where: { $0.color.hex == hex }) {
            self = .preset(preset)
        } else {
            self = .custom(accent)
        }
    }
}

extension AppearanceModel {
    /// The stored theme of `appearance` while it is installed, otherwise the default one. Unlike
    /// ``selectedTheme(for:)`` it keeps a theme that does not define the appearance: a card sets such a theme for both
    /// modes and the missing one shows the default look.
    public func storedThemeID(for appearance: Appearance) -> String {
        let id = appearance == .dark ? settings.darkTheme : settings.lightTheme
        return theme(id: id) == nil ? Theme.note62.id : id
    }

    /// The theme that serves both modes (the card that is selected), `nil` while the modes have different themes.
    public var sharedThemeID: String? {
        let light = storedThemeID(for: .light)
        return light == storedThemeID(for: .dark) ? light : nil
    }

    /// Different themes for the light and the dark mode: the page opens the advanced choice.
    public var usesSeparateThemes: Bool { sharedThemeID == nil }

    /// The card of a theme: one theme for both modes. A mode the theme does not define shows the default look.
    @discardableResult
    public func selectForBothModes(theme id: String) -> Bool {
        guard theme(id: id) != nil else { return false }
        update {
            $0.lightTheme = id
            $0.darkTheme = id
        }
        return true
    }

    /// Closing the advanced choice: the theme of `appearance` (the mode the window shows) for both modes.
    public func useOneTheme(from appearance: Appearance) {
        selectForBothModes(theme: storedThemeID(for: appearance))
    }

    /// The circle of the row of accent colors that is selected.
    public var accentChoice: AccentChoice { AccentChoice(accent) }
}
