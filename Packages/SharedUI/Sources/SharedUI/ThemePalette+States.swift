import SwiftUI
import ThemeKit

// The tiles of the states of a row (under the pointer, selected): a tile is used only when every foreground the row
// draws holds on it as it is; otherwise a tile derived for the part, otherwise none (docs/14). The foregrounds are
// never changed by a state.

extension ThemePalette {
    /// The foreground colors the views draw, as numbers, with the tiles of the two states. Kept next to the colors of
    /// the palette; the tiles are chosen against them.
    struct Members: Equatable, Sendable {
        var text: RGBA
        var muted: RGBA
        var faint: RGBA
        var accent: RGBA
        var danger: RGBA
        var dangerText: RGBA
        var success: RGBA
        var warning: RGBA
        /// The tag and the priority of a task, drawn straight on the row.
        var tag: RGBA
        var priority: RGBA
        var accentText: RGBA
        var treeFolder: RGBA
        var treeFile: RGBA
        var treeIcon: RGBA
        var noteBarText: RGBA
        var inspectorTabIcon: RGBA
        var inspectorTabIconActive: RGBA
        var statusBarIcon: RGBA
        /// The tiles of the two states (translucent).
        var hoverTile: RGBA
        var selectionTile: RGBA
    }

    /// The foregrounds of a palette that a row draws on the tile of a state, with the contrast each must hold: what is
    /// drawn in a part (the sidebar adds the tree, the bar of the note its path, ...) or on the page (where the tag,
    /// the priority, the links and the state colors of a task row are).
    static func tileSet(for area: Area?) -> [(path: WritableKeyPath<Members, RGBA>, minimum: Double)] {
        var set: [(path: WritableKeyPath<Members, RGBA>, minimum: Double)] = [
            (\.text, Contrast.aaNormalText), (\.muted, Contrast.aaLargeText), (\.faint, Contrast.aaLargeText),
            (\.danger, Contrast.aaLargeText), (\.dangerText, Contrast.aaNormalText),
        ]
        switch area {
        case nil, .page?:
            set += [
                (\.accent, Contrast.aaLargeText), (\.success, Contrast.aaNormalText),
                (\.warning, Contrast.aaNormalText),
                (\.tag, Contrast.aaNormalText), (\.priority, Contrast.aaNormalText),
                (\.accentText, Contrast.aaNormalText),
            ]
        case .sidebar?:
            set += [
                (\.treeFolder, Contrast.aaNormalText), (\.treeFile, Contrast.aaNormalText),
                (\.treeIcon, Contrast.aaLargeText),
            ]
        case .noteBar?: set += [(\.noteBarText, Contrast.aaNormalText)]
        case .inspector?: set += [(\.inspectorTabIcon, Contrast.aaLargeText)]
        case .statusBar?: set += [(\.statusBarIcon, Contrast.aaLargeText)]
        case .toolbar?, .rail?, .tabBar?, .activeTab?: break
        }
        return set
    }

    /// The palette with the tiles of its two states chosen, against the foregrounds it really has. The pointer: the
    /// tile of the theme when every foreground of `tileSet` holds on it as it is, else the foreground of the part at
    /// 10, 6 or 3 % when they hold on that, else no tile. The selection of a part: the pair of the part (the tile
    /// and the text of the selected row, `accentText`; an explicit `tree.selection.fg` is that text) with the same
    /// rule for the other foregrounds; a part that has no pair that holds gets the foreground at 12, 6 or 3 %. On the
    /// page the soft accent is a chip, a pair of its own that is not a tile of a row.
    /// The share of its contrast on the part that a foreground keeps on a tile.
    static let tileKeeps = 0.7

    /// What a selected row keeps drawing besides its pair: the muted text and the marks, and the red of a failure.
    static var selectionSet: [(path: WritableKeyPath<Members, RGBA>, minimum: Double)] {
        [
            (\.muted, Contrast.aaLargeText), (\.faint, Contrast.aaLargeText), (\.danger, Contrast.aaLargeText),
            (\.dangerText, Contrast.aaNormalText),
        ]
    }

    func resolvingTiles(for area: Area?, selectionMinimum: Double = Contrast.aaNormalText) -> ThemePalette {
        var palette = self
        // A flat part has one color, a part with a gradient several: everything has to hold on each.
        let bar = area.flatMap { gradientGrounds(of: $0) } ?? [base]
        let ink = Self.resolveForeground(on: bar, candidates: [members.text])
        // What a tile must keep of a foreground: the contrast it needs, but a tile may not take away more than 30 % of
        // what the foreground has on the part (a quiet mark that has little keeps a little). What does not hold on the
        // part itself is a bad token of the theme: no tile can help it, it is not asked of one.
        func kept(_ entries: [(path: WritableKeyPath<Members, RGBA>, minimum: Double)]) -> [(
            color: RGBA, minimum: Double
        )] {
            entries.compactMap { entry in
                let color = members[keyPath: entry.path]
                let ratio = Self.worstRatio(color, on: bar)
                return ratio >= entry.minimum ? (color, min(entry.minimum, ratio * Self.tileKeeps)) : nil
            }
        }
        let set = kept(Self.tileSet(for: area))
        func tiles(_ amounts: [Double]) -> [RGBA] { amounts.map { ink.withAlpha($0) } }
        let pointer = Self.resolveState(
            options: ([members.hoverTile] + tiles([0.10, 0.06, 0.03])).map { (tile: $0, foreground: members.text) },
            minimum: Contrast.aaNormalText, on: bar, fallback: ink, alsoOnTile: set)
        palette.members.hoverTile = pointer.tile
        palette.hover = pointer.tile.color
        if let area, area != .page {
            let onTileOnly = spec(for: area)?.selectedOnTileOnly ?? false
            let selected = Self.resolveState(
                options: [(tile: members.selectionTile, foreground: members.accentText)]
                    + tiles([0.12, 0.06, 0.03]).map { (tile: $0, foreground: ink) },
                minimum: selectionMinimum, on: bar, fallback: ink,
                alsoOnTile: onTileOnly ? [] : kept(Self.selectionSet), onTileOnly: onTileOnly)
            palette.members.selectionTile = selected.tile
            palette.members.accentText = selected.foreground
            palette.accentSoft = selected.tile.color
            palette.accentText = selected.foreground.color
            // Drawn only on the selection tile: decided last, against the tile that is really painted.
            let onTile = bar.map { selected.tile.composited(over: $0) }
            let icon = Self.resolveForeground(
                on: onTile, candidates: [members.inspectorTabIconActive, selected.foreground],
                minimum: Contrast.aaLargeText)
            palette.members.inspectorTabIconActive = icon
            palette.parts.inspectorTabIconActive = icon.color
        }
        return palette
    }

    /// The members of the palette of a theme (the page, before any part is derived from it).
    static func members(of tokens: ResolvedTokens) -> Members {
        let page = [tokens[.background].withAlpha(1)]
        let status = statusColors(tokens: tokens, over: page, fallback: tokens[.text])
        // The red a theme sets gives way where it does not read, like in a part; the fixed one is kept as it is.
        func danger(_ token: ColorToken, _ minimum: Double) -> RGBA {
            guard tokens.sets(token) else { return tokens[token] }
            return readableDanger(
                tokens: tokens, minimum: minimum, over: page, text: token == .stateDangerText, else: tokens[.text])
        }
        return Members(
            text: tokens[.text], muted: tokens[.textMuted], faint: tokens[.syntaxMarker], accent: tokens[.accent],
            danger: danger(.stateDanger, Contrast.aaLargeText),
            dangerText: danger(.stateDangerText, Contrast.aaNormalText),
            success: status.success, warning: status.warning, tag: tokens[.tagFG], priority: tokens[.syntaxPriority],
            accentText: tokens[.dateFG], treeFolder: tokens[.treeFolder], treeFile: tokens[.treeFile],
            treeIcon: tokens[.treeIcon], noteBarText: tokens[.noteBarFG], inspectorTabIcon: tokens[.inspectorTabIcon],
            inspectorTabIconActive: tokens[.inspectorTabIconActive], statusBarIcon: tokens[.statusBarIcon],
            hoverTile: tokens[.hoverBG], selectionTile: tokens[.dateBG])
    }
}
