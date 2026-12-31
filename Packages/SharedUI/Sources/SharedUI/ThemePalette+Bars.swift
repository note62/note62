import SwiftUI
import ThemeKit

/// The bars of the iPhone and the iPad (docs/09 and docs/14).
extension ThemePalette {
    /// The color scheme of the bars of the system: it follows the color the bar is painted with, not the appearance of
    /// the theme, because the system draws the clock and the title in it.
    public var barColorScheme: ColorScheme {
        // A part with the gradient of the sidebar paints no bar: the top of the gradient shows through.
        guard paintsGradient, let top = resolved.gradientColors(of: .sidebar)?.top else { return paintedBarColorScheme }
        return Self.colorScheme(on: top)
    }

    /// The color scheme of a bar that is painted with `toolbar.bg` everywhere, also when it is opened from a part with
    /// the gradient: the one of the date sheet.
    public var paintedBarColorScheme: ColorScheme { Self.colorScheme(on: scoped(to: .toolbar).base) }

    private static func colorScheme(on bar: RGBA) -> ColorScheme {
        worstRatio(.white, on: [bar]) > worstRatio(.black, on: [bar]) ? .dark : .light
    }

    /// The colors of the bottom bar of the iPhone (`bottomBar.*`).
    public struct BottomBar: Equatable, Sendable {
        /// The palette for what lies on the bar: the places (`muted`) and the status line.
        public var palette: ThemePalette
        public var background: Color
        /// The icon and the label of the active place.
        public var active: Color
        /// The tile of the active place, `nil` when the theme has none.
        public var tile: Color?
        /// A save that failed, in the status line.
        public var failure: Color
        var activeRGBA: RGBA
    }

    private static let bottomBarTokens: [ColorToken] = [
        .bottomBarBG, .bottomBarIcon, .bottomBarIconActive, .bottomBarActiveBG,
    ]

    /// A theme that sets none of the tokens keeps the frame of the app with the accent for the active place.
    ///
    /// Dark text on a light tile over a dark bar is a pair of its own: the text of the tile has to read on the tile
    /// only. Without a tile the active place takes the first color of the pair that reads on the bar.
    public var bottomBar: BottomBar {
        guard Self.bottomBarTokens.contains(where: defined.contains) else {
            return BottomBar(
                palette: self, background: chrome, active: accentText, tile: nil, failure: stateColors.danger,
                activeRGBA: members.accentText)
        }
        let page = scoped(to: .page)
        let bar = resolved[.bottomBarBG].composited(over: resolved[.background].withAlpha(1))
        var palette = page
        palette.apply(page.foregrounds(onOpaque: bar, ownHover: true, muted: resolved[.bottomBarIcon]))
        palette.background = bar.color
        palette.chrome = bar.color
        palette.base = bar
        palette = palette.resolvingTiles(for: .page)
        palette.origin = .palette(page)

        let tile = resolved[.bottomBarActiveBG]
        let drawsTile = style.ribbon.item == .tile && tile.alpha > 0
        let active =
            drawsTile
            ? Self.resolveForeground(on: tile.composited(over: bar), candidates: [resolved[.bottomBarIconActive]])
            : Self.resolveForeground(
                on: bar,
                candidates: [resolved[.bottomBarIconActive]] + (tile.alpha > 0 ? [tile.composited(over: bar)] : [])
                    + [palette.members.accent])
        return BottomBar(
            palette: palette, background: bar.color, active: active.color, tile: drawsTile ? tile.color : nil,
            failure: palette.dangerText, activeRGBA: active)
    }
}
