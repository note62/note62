import SwiftUI
import ThemeKit

// The palette of a row in a state (under the pointer, selected): one source of truth for the foregrounds drawn on the
// tile of a state (docs/14).

extension ThemePalette {
    /// The foreground colors the views draw on the tile of a state, as numbers, with the tiles of the two states.
    /// Kept next to the colors of the palette; the palette of a state is computed from them.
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

        /// Every foreground with the contrast it must hold on the tile of a state (text 4.5 : 1, icons 3 : 1).
        static var minimums: [(path: WritableKeyPath<Members, RGBA>, minimum: Double)] {
            [
                (\.text, Contrast.aaNormalText), (\.muted, Contrast.aaLargeText), (\.faint, Contrast.aaLargeText),
                (\.accent, Contrast.aaLargeText), (\.danger, Contrast.aaLargeText),
                (\.dangerText, Contrast.aaNormalText), (\.success, Contrast.aaNormalText),
                (\.warning, Contrast.aaNormalText), (\.tag, Contrast.aaNormalText),
                (\.priority, Contrast.aaNormalText), (\.accentText, Contrast.aaLargeText),
                (\.treeFolder, Contrast.aaNormalText), (\.treeFile, Contrast.aaNormalText),
                (\.treeIcon, Contrast.aaLargeText), (\.noteBarText, Contrast.aaNormalText),
                (\.inspectorTabIcon, Contrast.aaLargeText), (\.inspectorTabIconActive, Contrast.aaLargeText),
                (\.statusBarIcon, Contrast.aaLargeText),
            ]
        }
    }

    /// The palettes of the states of this palette (computed with it, never compared).
    indirect enum States: Equatable, Sendable {
        case none
        case palettes(hover: ThemePalette, selected: ThemePalette)

        static func == (lhs: States, rhs: States) -> Bool { true }
    }

    /// The palette for a row under the pointer or selected: every foreground the row draws is one that holds its
    /// contrast on the tile of that state (the others are replaced by the verified foreground of the part). A view
    /// that draws a state takes its colors from here, not from the base palette: `let chrome = chrome.inState(...)`.
    public func inState(selected: Bool = false, hovering: Bool = false) -> ThemePalette {
        guard case .palettes(let hover, let selectedPalette) = states else { return self }
        if selected { return selectedPalette }
        return hovering ? hover : self
    }

    /// The palette with the palettes of its two states computed. The bar is `base`.
    func withStates() -> ThemePalette {
        var palette = self
        palette.states = .none
        let bar = base
        let fallback = Self.resolveForeground(on: bar, candidates: [members.text])
        // Under the pointer the soft accent text stays what it is: it is drawn on the chip (`accentSoft`), a pair of its
        // own, not on the tile of the row. On a selected row it is the text of the row, on the selection tile.
        let hover = statePalette(tile: members.hoverTile, bar: bar, fallback: fallback, adjustAccentText: false)
        let selected = statePalette(tile: members.selectionTile, bar: bar, fallback: fallback, adjustAccentText: true)
        palette.states = .palettes(hover: hover, selected: selected)
        return palette
    }

    /// This palette with every foreground checked on `tile` over `bar`: a foreground that does not hold is replaced.
    private func statePalette(tile: RGBA, bar: RGBA, fallback: RGBA, adjustAccentText: Bool) -> ThemePalette {
        let onTile = tile.composited(over: bar)
        var adjusted = members
        for entry in Members.minimums where adjustAccentText || entry.path != \Members.accentText {
            let color = adjusted[keyPath: entry.path]
            let holds = Contrast.ratio(color.composited(over: onTile), onTile) >= entry.minimum
            if !holds {
                adjusted[keyPath: entry.path] = Self.resolveForeground(
                    on: onTile, candidates: [fallback], minimum: entry.minimum)
            }
        }
        var palette = self
        palette.states = .none
        palette.members = adjusted
        palette.applyMembers()
        return palette
    }

    /// Sets the colors of the palette from `members`.
    mutating func applyMembers() {
        text = members.text.color
        muted = members.muted.color
        faint = members.faint.color
        accent = members.accent.color
        danger = members.danger.color
        dangerText = members.dangerText.color
        success = members.success.color
        warning = members.warning.color
        tag = members.tag.color
        priority = members.priority.color
        accentText = members.accentText.color
        parts.treeFolder = members.treeFolder.color
        parts.treeFile = members.treeFile.color
        parts.treeIcon = members.treeIcon.color
        parts.noteBarText = members.noteBarText.color
        parts.inspectorTabIcon = members.inspectorTabIcon.color
        parts.inspectorTabIconActive = members.inspectorTabIconActive.color
        parts.statusBarIcon = members.statusBarIcon.color
        statusRGBA = ["success": members.success, "warning": members.warning]
    }

    /// The members of the palette of a theme (the page, before any part is derived from it).
    static func members(of tokens: ResolvedTokens, dark: Bool) -> Members {
        let status = statusColors(
            dark: dark, tokens: tokens, over: tokens[.background].withAlpha(1), fallback: tokens[.text])
        return Members(
            text: tokens[.text], muted: tokens[.textMuted], faint: tokens[.syntaxMarker], accent: tokens[.accent],
            danger: dangerRGBA(dark: dark, text: false), dangerText: dangerRGBA(dark: dark, text: true),
            success: status.success, warning: status.warning, tag: tokens[.tagFG], priority: tokens[.syntaxPriority],
            accentText: tokens[.dateFG],
            treeFolder: tokens[.treeFolder], treeFile: tokens[.treeFile], treeIcon: tokens[.treeIcon],
            noteBarText: tokens[.noteBarFG], inspectorTabIcon: tokens[.inspectorTabIcon],
            inspectorTabIconActive: tokens[.inspectorTabIconActive], statusBarIcon: tokens[.statusBarIcon],
            hoverTile: tokens[.hoverBG], selectionTile: tokens[.dateBG])
    }
}
