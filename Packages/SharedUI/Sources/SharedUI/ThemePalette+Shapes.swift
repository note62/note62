import SwiftUI
import ThemeKit

/// The colors the shapes of a theme need (`style`, docs/14).
extension ThemePalette {
    /// The stripe of the selected row (`style.selection` is `stripe`).
    public var selectionStripe: Color { selectionStripeRGBA.color }

    /// `tree.selection.stripe` where it shows on the tile of the selected row (3 : 1), else the text of that row.
    var selectionStripeRGBA: RGBA {
        let grounds = paintsGradient ? resolved.backgrounds(of: .sidebar) : [base]
        return selectionStripeRGBA(
            on: grounds.map { members.selectionTile.composited(over: $0) }, else: members.accentText)
    }

    func selectionStripeRGBA(on tiles: [RGBA], else text: RGBA) -> RGBA {
        Self.resolveForeground(
            on: tiles, candidates: [resolved[.treeSelectionStripe], text], minimum: Contrast.aaLargeText)
    }

    /// The line under the active tab (`style.tab` is `underline`), called on the palette of the bar of the tabs. A
    /// theme without `tab.active.indicator` gets the accent, or nothing but the text would mark the tab.
    public var tabUnderline: Color { resolved[.tabActiveIndicator].alpha > 0 ? parts.tabActiveIndicator : accent }

    /// The palette of the active tab drawn as a pill, called on the palette of the frame: the pair of the selected row
    /// (`tree.selection`) on the bar of the tabs. `background` is the color the pill paints.
    func tabPill() -> ThemePalette {
        let page = scoped(to: .page)
        let bar = page.scoped(to: .tabBar).base
        let found = page.foregrounds(
            onOpaque: page.resolved[.treeSelectionBG].composited(over: bar), ownHover: true,
            text: page.resolved[.treeSelectionFG])
        var palette = page
        palette.apply(found)
        palette.background = found.background.color
        palette.base = found.background
        palette.origin = .palette(page)
        return palette.resolvingTiles(for: .page)
    }
}

extension ThemeStyle {
    /// A row of the left panel with a second line under the name (Favorites, Recent), in points.
    public var twoLineRowHeight: Double { rowHeight + 12 }
}
