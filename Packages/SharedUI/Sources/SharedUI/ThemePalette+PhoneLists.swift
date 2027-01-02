import SwiftUI
import ThemeKit

// The lists of the phone lie on the page, not in the left panel, but their selected row has the same colors (#1741).

extension ThemePalette {
    /// The muted text of a row (a folder, a count), which has to read on the tile of a selected one.
    public func rowMuted(isSelected: Bool) -> Color { isSelected ? selectedRowMuted?.color ?? muted : muted }

    /// The page with the selected row of the left panel (`tree.selection`) in place of the soft accent, for a list on
    /// the page. Nothing else changes. A part of the window has its own selection already and a theme whose selection
    /// is the soft accent keeps what it had.
    ///
    /// The pair is used when its text reads on the tile and the text of the page reads there too. It need
    /// not hold on the page itself, which the text of a selected row never touches. Otherwise the soft accent stays,
    /// by the same rule, and after it comes a tile of the text color.
    public func withListSelection() -> ThemePalette {
        guard case .itself = origin else { return self }
        let pair = (tile: resolved[.treeSelectionBG], foreground: resolved[.treeSelectionFG])
        guard pair.tile != resolved[.dateBG] || pair.foreground != resolved[.dateFG] else { return self }
        // The name of a habit keeps the text color. One that does not read on the page either is not asked of a tile.
        let reads = Self.worstRatio(members.text, on: grounds) >= Contrast.aaNormalText
        let accent = (tile: members.selectionTile, foreground: members.accentText)
        let selected = Self.resolveState(
            options: [pair, accent]
                + [0.12, 0.06, 0.03].map { (tile: members.text.withAlpha($0), foreground: members.text) },
            minimum: Contrast.aaNormalText, on: grounds, fallback: members.text,
            alsoOnTile: reads ? [(color: members.text, minimum: Contrast.aaNormalText)] : [], onTileOnly: true)
        var palette = self
        palette.origin = .palette(self)
        palette.members.selectionTile = selected.tile
        palette.members.accentText = selected.foreground
        palette.selectedRowMuted = Self.resolveForeground(
            on: grounds.map { selected.tile.composited(over: $0) },
            candidates: [members.muted, resolved[.sidebarMuted], selected.foreground], minimum: Contrast.aaLargeText)
        palette.accentSoft = selected.tile.color
        palette.accentText = selected.foreground.color
        return palette
    }
}

extension View {
    /// On a list of the phone layout and the strip over it: the selected row has the colors of `tree.selection`.
    public func phoneListSelection() -> some View {
        transformEnvironment(\.themePalette) { $0 = $0.withListSelection() }
    }
}
