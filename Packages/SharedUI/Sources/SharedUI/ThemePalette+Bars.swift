import SwiftUI
import ThemeKit

/// The bars of the iPhone and the iPad (docs/09 and docs/14).
extension ThemePalette {
    /// The color scheme of the bars of the system: it follows the color the bar is painted with, not the appearance of
    /// the theme, because the system draws the clock and the title in it.
    public var barColorScheme: ColorScheme {
        // A part with a gradient paints no bar: the top of the gradient (`base`) shows through.
        paintsGradient ? Self.colorScheme(on: base) : paintedBarColorScheme
    }

    /// The color scheme of a bar that is painted with `toolbar.bg` everywhere, also when it is opened from a part with
    /// the gradient: the one of the date sheet.
    public var paintedBarColorScheme: ColorScheme { Self.colorScheme(on: scoped(to: .toolbar).base) }

    static func colorScheme(on bar: RGBA) -> ColorScheme { colorScheme(on: [bar]) }

    static func colorScheme(on grounds: [RGBA]) -> ColorScheme {
        worstRatio(.white, on: grounds) > worstRatio(.black, on: grounds) ? .dark : .light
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
        /// The dot of More: a red that shows on the bar, and one that shows on the tile of the active item.
        public var dot: Color { dotRGBA?.color ?? failure }
        public var activeDot: Color { activeDotRGBA?.color ?? dot }
        var dotRGBA: RGBA?
        var activeDotRGBA: RGBA?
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
        // Not text, so less contrast is enough; it stays red where the red of the theme does not show.
        func dot(on ground: RGBA) -> RGBA {
            let reds = [page.members.dangerText] + ["#FF8A80", "#B3261E"].compactMap { RGBA(hex: $0) }
            return Self.resolveForeground(on: ground, candidates: reds, minimum: 3)
        }
        let bar = resolved[.bottomBarBG].composited(over: resolved[.background].withAlpha(1))
        var palette = page
        palette.apply(page.foregrounds(onOpaque: bar, ownHover: true, muted: resolved[.bottomBarIcon]))
        palette.background = bar.color
        palette.chrome = bar.color
        palette.base = bar
        palette = palette.resolvingTiles(for: .page)
        palette.origin = .palette(page)

        let tile = resolved[.bottomBarActiveBG]
        // A tile from edge to edge would touch the edges of the bar: `full` is the usual tile here.
        let drawsTile = [.tile, .full].contains(style.ribbon.item) && tile.alpha > 0
        let active =
            drawsTile
            ? Self.resolveForeground(on: tile.composited(over: bar), candidates: [resolved[.bottomBarIconActive]])
            : Self.resolveForeground(
                on: bar,
                candidates: [resolved[.bottomBarIconActive]] + (tile.alpha > 0 ? [tile.composited(over: bar)] : [])
                    + [palette.members.accent])
        return BottomBar(
            palette: palette, background: bar.color, active: active.color, tile: drawsTile ? tile.color : nil,
            failure: palette.dangerText,
            dotRGBA: dot(on: bar), activeDotRGBA: drawsTile ? dot(on: tile.composited(over: bar)) : nil,
            activeRGBA: active)
    }

    /// The rail of the iPad (`rail.*`, `tabletRail.activeBg`, `style.ribbon.item`).
    public struct TabletRail: Equatable, Sendable {
        /// The palette for what lies on the rail.
        public var palette: ThemePalette
        /// What the rail is painted with.
        public var fill: AreaFill
        /// What lies behind the clock over the rail: the color beside it, of the bar or of the top of the gradient the
        /// column shows. The clock lies over both at once and has one color, so a rail with another color starts below
        /// it. `nil` when the rail has the same gradient, which goes on to the top.
        public var top: Color?
        /// The rail has another color than what is beside the clock, so its line and its items end below it too.
        public var startsBelowClock: Bool
        /// Home and Today while their note is on screen, and the active place without a mark.
        public var lit: Color
        /// The active place, on its mark or without one.
        public var active: Color
        /// The marks of the active place, at most one of them.
        public var tile: Color?
        public var stripe: Color?
        var activeRGBA: RGBA
    }

    /// A theme that sets neither a color for the rail nor a tile keeps the frame of the app with the accent for the
    /// active place; its `rail.icon` and the like stay with the Mac.
    ///
    /// - Parameter columnShown: the column with the gradient of the sidebar is beside the rail; without it the bar of
    ///   the note is, which has the color `toolbar.bg`.
    public func tabletRail(columnShown: Bool) -> TabletRail {
        let page = scoped(to: .page)
        let hasOwnColor = defined.contains(.railBG) || defined.contains(.railBGEnd)
        let isColored = hasOwnColor || hasSidebarGradient || defined.contains(.tabletRailActiveBG)
        let palette = isColored ? page.scoped(to: .rail) : page
        let lit = isColored ? palette.ribbonLitRGBA : page.members.accentText
        // A theme without a `toolbar.bg` of its own paints the bar with the top of the gradient.
        let gradientTop =
            columnShown || resolved.gradientAreas.contains(.toolbar) ? resolved.gradientColors(of: .sidebar)?.top : nil
        let continuesGradient = gradientTop != nil && !hasOwnColor
        var rail = TabletRail(
            palette: palette, fill: isColored ? palette.fill(of: .rail, inside: page) : .solid(page.chrome),
            top: continuesGradient ? nil : gradientTop?.color ?? page.scoped(to: .toolbar).chrome,
            startsBelowClock: hasOwnColor || (hasSidebarGradient && !continuesGradient), lit: lit.color,
            active: lit.color, tile: nil, stripe: nil, activeRGBA: lit)
        let tile = resolved[.tabletRailActiveBG]
        switch style.ribbon.item {
        case .tile where tile.alpha > 0, .full where tile.alpha > 0:
            let grounds = (palette.gradientGrounds(of: .rail) ?? [palette.base]).map { tile.composited(over: $0) }
            rail.activeRGBA = Self.resolveForeground(on: grounds, candidates: [resolved[.railIconActive]])
            rail.tile = tile.color
        case .stripe:
            rail.activeRGBA = palette.members.muted
            rail.stripe = isColored ? palette.ribbonStripe : page.accent
        case .tile, .full, .plain:
            break
        }
        rail.active = rail.activeRGBA.color
        return rail
    }
}
