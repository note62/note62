import SwiftUI
import ThemeKit

// The rule of the parts of the window that the theme colors, and of the surfaces and tints (docs/14).

extension ThemePalette.Area {
    /// What the part is physically drawn over: `nil` is the window (the frame), the active tab lies in the bar of the
    /// tabs. The background of a part is composed over its parent, recursively, never straight over the page.
    public var parent: ThemePalette.Area? {
        guard let windowArea, let parent = windowArea.parent else { return nil }
        return ThemePalette.Area(parent)
    }

    /// The part of the hierarchy of the window (ThemeKit, the one source of it), `nil` for a page.
    public var windowArea: WindowArea? {
        switch self {
        case .toolbar: .toolbar
        case .rail: .rail
        case .sidebar: .sidebar
        case .tabBar: .tabBar
        case .activeTab: .activeTab
        case .noteBar: .noteBar
        case .inspector: .inspector
        case .statusBar: .statusBar
        case .page: nil
        }
    }

    init(_ area: WindowArea) {
        switch area {
        case .toolbar: self = .toolbar
        case .rail: self = .rail
        case .sidebar: self = .sidebar
        case .tabBar: self = .tabBar
        case .activeTab: self = .activeTab
        case .noteBar: self = .noteBar
        case .inspector: self = .inspector
        case .statusBar: self = .statusBar
        }
    }
}

extension ThemePalette {
    // MARK: - Foregrounds of a part the theme colors itself

    /// The rule of the parts of the window (docs/14): when a theme sets the background or the foreground of a part,
    /// every foreground the views of the part draw (text, muted text and icons, the hover tile, the accent, the
    /// selected state, danger) must be readable on that background. A color the palette already has is kept when it
    /// holds the contrast; otherwise it is derived from the foreground of the part. A part the theme leaves alone
    /// has no foregrounds to fix (`nil`), its palette is the general one.
    struct Foregrounds: Equatable {
        /// The background of the part, over the window background.
        var background: RGBA
        /// What the foregrounds were chosen against: the background, or the colors of a gradient.
        var grounds: [RGBA]
        var text: RGBA
        var muted: RGBA
        /// The tile under the pointer, translucent.
        var hover: RGBA
        /// Chevrons and the marks next to a name: quiet, but an icon all the same.
        var faint: RGBA
        /// The edges of controls and the hairlines between the parts: visible, not loud.
        var border: RGBA
        var hairline: RGBA
        var accent: RGBA
        /// The fill of a primary button and its label (3 : 1 on the background, 4.5 : 1 on the fill).
        var accentFill: RGBA
        var onAccentFill: RGBA
        var accentText: RGBA
        /// The selected state: the tile (translucent) and its text.
        var selection: RGBA
        var danger: RGBA
        var dangerText: RGBA
        var success: RGBA
        var warning: RGBA
    }

    struct AreaSpec {
        var background: RGBA
        var foreground: RGBA
        var text: RGBA
        var muted: RGBA
        /// The tokens that make the part "colored by the theme".
        var own: [ColorToken]
        /// The pair of the selected state the part draws, and the contrast it needs.
        var selectedText: RGBA
        var selectedTile: RGBA
        var selectedMinimum: Double
        /// The text of the selected state is drawn on its tile only and need not hold on the part itself.
        var selectedOnTileOnly = false
        /// A part whose own background is no longer the frame always gets its own hover tile.
        var alwaysOwnHover = false
        /// What the part is drawn over (see ``ThemePalette/parentBackground(of:)``); the page when not given.
        var parent: RGBA?
        /// Every opaque color of a part with a gradient; `nil` for a flat one.
        var gradient: [RGBA]?
        /// The contrast of the muted color: 3 : 1 for a part (icons), 4.5 : 1 on a surface that carries text.
        var mutedMinimum = Contrast.aaLargeText
    }

    func spec(for area: Area) -> AreaSpec? {
        let tokens = resolved
        switch area {
        case .toolbar:
            // Without its own colors the bar is the header of the sidebar, so it is colored when the sidebar is.
            return AreaSpec(
                background: tokens[.toolbarBG], foreground: tokens[.toolbarFG], text: tokens[.sidebarFG],
                muted: tokens[.toolbarFG],
                own: [.toolbarBG, .toolbarFG, .sidebarBG, .sidebarBGEnd, .sidebarFG, .sidebarMuted],
                selectedText: tokens[.treeSelectionFG], selectedTile: tokens[.treeSelectionBG],
                selectedMinimum: Contrast.aaNormalText)
        case .rail:
            return AreaSpec(
                background: tokens[.railBG], foreground: tokens[.railIcon], text: tokens[.text],
                muted: tokens[.railIcon],
                own: [.railBG, .railIcon, .railIconActive, .railActiveBG, .sidebarBGEnd],
                selectedText: tokens[.railIconActive],
                selectedTile: tokens[.railActiveBG], selectedMinimum: Contrast.aaLargeText,
                // What the ribbon draws without the tile has a color of its own (`ribbonLit`).
                selectedOnTileOnly: defined.contains(.railActiveBG))
        case .sidebar:
            return AreaSpec(
                background: tokens[.sidebarBG], foreground: tokens[.sidebarFG], text: tokens[.sidebarFG],
                muted: tokens[.sidebarMuted],
                own: [.sidebarBG, .sidebarBGEnd, .sidebarFG, .sidebarMuted], selectedText: tokens[.treeSelectionFG],
                selectedTile: tokens[.treeSelectionBG], selectedMinimum: Contrast.aaNormalText)
        case .tabBar:
            return AreaSpec(
                background: tokens[.tabBarBG], foreground: tokens[.tabBarFG], text: tokens[.text],
                muted: tokens[.tabBarFG],
                own: [.tabBarBG, .tabBarFG], selectedText: tokens[.dateFG], selectedTile: tokens[.dateBG],
                selectedMinimum: Contrast.aaNormalText)
        case .activeTab:
            return AreaSpec(
                background: tokens[.tabActiveBG], foreground: tokens[.tabActiveFG], text: tokens[.tabActiveFG],
                muted: tokens[.textMuted], own: [.tabActiveBG, .tabActiveFG], selectedText: tokens[.dateFG],
                selectedTile: tokens[.dateBG], selectedMinimum: Contrast.aaNormalText)
        case .noteBar:
            return AreaSpec(
                background: tokens[.noteBarBG], foreground: tokens[.noteBarFG], text: tokens[.text],
                muted: tokens[.noteBarIcon],
                own: [.noteBarBG, .noteBarFG, .noteBarIcon], selectedText: tokens[.dateFG],
                selectedTile: tokens[.dateBG],
                selectedMinimum: Contrast.aaNormalText)
        case .inspector:
            return AreaSpec(
                background: tokens[.inspectorBG], foreground: tokens[.inspectorFG], text: tokens[.inspectorFG],
                muted: tokens[.textMuted], own: [.inspectorBG, .inspectorFG], selectedText: tokens[.treeSelectionFG],
                selectedTile: tokens[.treeSelectionBG], selectedMinimum: Contrast.aaNormalText)
        case .statusBar:
            return AreaSpec(
                background: tokens[.statusBarBG], foreground: tokens[.statusBarFG], text: tokens[.text],
                muted: tokens[.statusBarFG],
                own: [.statusBarBG, .statusBarFG], selectedText: tokens[.dateFG], selectedTile: tokens[.dateBG],
                selectedMinimum: Contrast.aaNormalText, alwaysOwnHover: true)
        case .page:
            return nil
        }
    }

    /// What a part is physically drawn over: the opaque background of the window (the frame), or, for a part inside
    /// another (the active tab in the bar of the tabs), the composed background of that one. Called on the palette
    /// of the frame.
    func parentBackground(of area: Area) -> RGBA {
        guard let windowArea = area.windowArea else { return resolved[.background].withAlpha(1) }
        return resolved.parentBackground(of: windowArea)
    }

    /// The foregrounds of a part, or `nil` when the theme sets neither its background nor its foreground. `frame` is
    /// the palette of the frame of the window when this is not it.
    func foregrounds(for area: Area, frame: ThemePalette? = nil) -> Foregrounds? {
        guard var part = spec(for: area) else { return nil }
        guard part.own.contains(where: { defined.contains($0) }) else { return nil }
        part.parent = (frame ?? self).parentBackground(of: area)
        part.gradient = gradientGrounds(of: area)
        part.background = hardestBackground(of: area, for: part.foreground, else: part.background)
        return derive(part)
    }

    /// The one place where a foreground is chosen for a background: the first of `candidates` that holds `minimum`
    /// as it is drawn (a translucent candidate over the background), then black or white, whichever holds, then the
    /// better of the two. Nothing is accepted without being measured. Parts, surfaces and tints all use it.
    static func resolveForeground(
        on background: RGBA, candidates: [RGBA], minimum: Double = Contrast.aaNormalText
    ) -> RGBA {
        resolveForeground(on: [background], candidates: candidates, minimum: minimum)
    }

    /// The contrast of `color` as it is drawn where it reads worst.
    static func worstRatio(_ color: RGBA, on grounds: [RGBA]) -> Double {
        grounds.map { Contrast.ratio(color.composited(over: $0), $0) }.min() ?? 1
    }

    static func resolveForeground(
        on grounds: [RGBA], candidates: [RGBA], minimum: Double = Contrast.aaNormalText
    ) -> RGBA {
        func drawn(_ color: RGBA) -> Double { worstRatio(color, on: grounds) }
        let all = candidates + [RGBA.black, RGBA.white]
        if let holding = all.first(where: { drawn($0) >= minimum }) { return holding }
        return all.max { drawn($0) < drawn($1) } ?? RGBA.black
    }

    /// The one function that chooses a state background of a part (the pointer, the selection, anything with a tile of
    /// its own) together with the foreground drawn on it: the first of `options` whose foreground holds `minimum` on
    /// the part and on the tile over it. When none does, the tile is dropped (transparent) and the foreground is the
    /// verified one of the part: an unchecked pair is never used.
    static func resolveState(
        options: [(tile: RGBA, foreground: RGBA)], minimum: Double, on background: RGBA, fallback: RGBA,
        alsoOnTile: [(color: RGBA, minimum: Double)] = []
    ) -> (tile: RGBA, foreground: RGBA) {
        resolveState(
            options: options, minimum: minimum, on: [background], fallback: fallback, alsoOnTile: alsoOnTile)
    }

    static func resolveState(
        options: [(tile: RGBA, foreground: RGBA)], minimum: Double, on grounds: [RGBA], fallback: RGBA,
        alsoOnTile: [(color: RGBA, minimum: Double)] = [], onTileOnly: Bool = false
    ) -> (tile: RGBA, foreground: RGBA) {
        for option in options {
            let tiles = grounds.map { option.tile.composited(over: $0) }
            let extras = alsoOnTile.allSatisfy { worstRatio($0.color, on: tiles) >= $0.minimum }
            let reads =
                (onTileOnly || worstRatio(option.foreground, on: grounds) >= minimum)
                && worstRatio(option.foreground, on: tiles) >= minimum
            if reads && extras { return option }
        }
        let foreground = resolveForeground(on: grounds, candidates: [fallback], minimum: minimum)
        return (RGBA(red: 0, green: 0, blue: 0, alpha: 0), foreground)
    }

    /// The foregrounds that hold their contrast on the background of `part`, the colors the palette already has
    /// kept when they hold.
    private func derive(_ part: AreaSpec) -> Foregrounds {
        let page = part.parent ?? resolved[.background].withAlpha(1)
        let background = part.background.composited(over: page)
        let grounds = part.gradient ?? [background]
        // The foreground of the part is a candidate, never taken as it is: a theme may set only the background, and
        // the foreground is then the text of the page (dark) on a dark bar.
        let foreground = Self.resolveForeground(on: grounds, candidates: [part.foreground])
        func ratio(_ color: RGBA) -> Double { Self.worstRatio(color, on: grounds) }
        func faded(_ amount: Double) -> RGBA { foreground.withAlpha(amount).composited(over: background) }
        // The tile of the part itself: the foreground at 10 %, 6 %, 3 %, so that a mid-gray background keeps its text.
        func ownTiles(_ amounts: [Double]) -> [RGBA] { amounts.map { foreground.withAlpha($0) } }
        // The state backgrounds (pointer, selection) and the foreground drawn on each are chosen together, by one
        // function: the token of the theme when some foreground holds on it, else a tile derived for the part.
        // The foregrounds that views draw on the tile without being able to change with the state (the muted text of
        // a row, the red of a failure) must hold on the tile as well.
        let muted =
            [part.muted, faded(0.7), faded(0.85)].first {
                ratio($0) >= part.mutedMinimum
            } ?? foreground
        let dangerText = Self.readableDanger(
            dark: isDark, minimum: Contrast.aaNormalText, over: grounds, text: true, else: foreground)
        let themeHover = defined.contains(.hoverBG) && !part.alwaysOwnHover ? [resolved[.hoverBG]] : []
        let hoverState = Self.resolveState(
            options: (themeHover + ownTiles([0.10, 0.06, 0.03])).flatMap { tile in
                [part.text, foreground].map { (tile: tile, foreground: $0) }
            }, minimum: Contrast.aaNormalText, on: grounds, fallback: foreground,
            alsoOnTile: [(muted, Contrast.aaLargeText), (dangerText, Contrast.aaNormalText)])
        let hover = hoverState.tile
        let text = hoverState.foreground
        let accent = Self.readableAccent(resolved[.accent], over: grounds, else: foreground)
        let themeSelection = part.alwaysOwnHover ? [] : [(tile: part.selectedTile, foreground: part.selectedText)]
        let selectionState = Self.resolveState(
            options: themeSelection + ownTiles([0.12, 0.06, 0.03]).map { (tile: $0, foreground: foreground) },
            minimum: part.selectedMinimum, on: grounds, fallback: foreground, onTileOnly: part.selectedOnTileOnly)
        let fill = [accent, foreground].first { ratio($0) >= Contrast.aaLargeText } ?? foreground
        let fillBase = fill.composited(over: background)
        let labels = [RGBA.white, RGBA.black]
        let onFill =
            labels.first { Contrast.ratio($0, fillBase) >= Contrast.aaNormalText }
            ?? labels.max { Contrast.ratio($0, fillBase) < Contrast.ratio($1, fillBase) } ?? .white
        let danger = Self.readableDanger(
            dark: isDark, minimum: Contrast.aaLargeText, over: grounds, text: false, else: foreground)
        let status = Self.statusColors(dark: isDark, tokens: resolved, over: grounds, fallback: text)
        let hairlineOriginal = resolved[.divider]
        func visible(_ line: RGBA) -> RGBA {
            ratio(line) >= Self.lineContrast ? line : foreground.withAlpha(0.25).composited(over: background)
        }
        return Foregrounds(
            background: background, grounds: grounds, text: text, muted: muted, hover: hover,
            faint: ratio(resolved[.syntaxMarker]) >= Contrast.aaLargeText ? resolved[.syntaxMarker] : muted,
            border: visible(resolved[.border]), hairline: visible(hairlineOriginal),
            accent: accent, accentFill: fill, onAccentFill: onFill,
            accentText: selectionState.foreground, selection: selectionState.tile, danger: danger,
            dangerText: dangerText, success: status.success, warning: status.warning)
    }

    /// The palette of a surface that draws its own opaque background `token` (`agent.composerBg`, `diff.removedBg`):
    /// the original palette of the theme with the foregrounds that hold their contrast on that color, by the same
    /// rule as the parts. Over the page background itself it is the page palette.
    public func onSurface(_ token: ColorToken) -> ThemePalette {
        let page = scoped(to: .page)
        guard let found = page.surfaceForegrounds(token) else { return page }
        var palette = page
        palette.apply(found)
        palette.background = found.background.color
        palette.base = found.background
        palette.origin = .palette(page)
        palette = palette.resolvingTiles(for: .page)
        // A surface is derived from the page like a part is: the page palette inside it is the original one.
        palette.origin = .palette(page)
        return palette
    }

    /// Whether the theme colors the part (sets its background or foreground), so that the palette of the part differs
    /// from the general one.
    public func isColored(_ area: Area) -> Bool { foregrounds(for: area) != nil }

    /// The accent on a part whose background it would not read on (#1036: the accent of the user on the dark chrome of
    /// the inspector): the same hue moved toward black or white until it holds `aaLargeText`, not a neutral color,
    /// so that the dots, the chip and the primary button of the part stay the accent. `fallback` only if no shade holds.
    static func readableAccent(_ accent: RGBA, over background: RGBA, else fallback: RGBA) -> RGBA {
        readableAccent(accent, over: [background], else: fallback)
    }

    static func readableAccent(
        _ accent: RGBA, over grounds: [RGBA], atLeast minimum: Double = Contrast.aaLargeText, else fallback: RGBA
    ) -> RGBA {
        func ratio(_ color: RGBA) -> Double { worstRatio(color, on: grounds) }
        guard ratio(accent) < minimum else { return accent }
        let target = ratio(.black) >= ratio(.white) ? RGBA.black : .white
        for step in 1...20 {
            let shade = accent.withAlpha(1).mixed(with: target, amount: Double(step) / 20)
            if ratio(shade) >= minimum { return shade }
        }
        return fallback
    }

    /// A `tree.icon` that is the accent (the Modern theme, #1106) stays readable on the sidebar, also when the theme
    /// does not color it: the same hue, darkened or lightened until it holds on the row at rest and under the pointer.
    mutating func keepAccentTreeIconReadable(in area: Area) {
        let token = resolved[.treeIcon]
        guard area == .sidebar, token == resolved[.accent] else { return }
        let grounds = gradientGrounds(of: area) ?? [base]
        let hovered = grounds.map { members.hoverTile.composited(over: $0) }
        let atRest = Self.readableAccent(token, over: grounds, else: members.muted)
        applyParts([.treeIcon: Self.readableAccent(atRest, over: hovered, else: members.muted)])
    }

    /// The foregrounds on the surface `token`, or `nil` over the page background itself. Call on the page palette.
    func surfaceForegrounds(_ token: ColorToken) -> Foregrounds? {
        let pageBackground = resolved[.background].withAlpha(1)
        let color = resolved[token].composited(over: pageBackground)
        if color == pageBackground { return nil }
        return foregrounds(onOpaque: color, ownHover: true)
    }

    /// The foregrounds that hold on an opaque color: the text of the theme when it holds, otherwise the best of the
    /// text, black and white. `muted` is the quiet color of the theme there, when it is not the one of the page.
    func foregrounds(onOpaque color: RGBA, ownHover: Bool, muted: RGBA? = nil) -> Foregrounds {
        let foreground = Self.resolveForeground(on: color, candidates: [resolved[.text]])
        return derive(
            AreaSpec(
                background: color, foreground: foreground, text: resolved[.text],
                muted: muted ?? resolved[.textMuted],
                own: [], selectedText: resolved[.dateFG], selectedTile: resolved[.dateBG],
                selectedMinimum: Contrast.aaNormalText, alwaysOwnHover: ownHover, mutedMinimum: Contrast.aaNormalText))
    }

    /// The background a foreground color of the palette may be used on (every foreground has exactly one).
    public enum Ground: Sendable, Equatable {
        /// The background of the place the palette belongs to: the page, a part, a surface or a tint.
        case surface
        /// The soft accent tile (`accentSoft`).
        case accentTile
        /// The fill of the primary button.
        case accentFill
        /// The background of the lines added or removed in a diff, and only there.
        case diffAdded
        case diffRemoved
    }

    /// The declared ground of every foreground member of the palette. The test checks that each foreground is
    /// listed here and that it holds its contrast on that ground in every theme.
    public static let foregroundGrounds: [String: Ground] = [
        "text": .surface, "muted": .surface, "faint": .surface, "accent": .surface, "danger": .surface,
        "dangerText": .surface, "success": .surface, "warning": .surface, "priority": .surface, "tag": .surface,
        "border": .surface, "hairline": .surface, "divider": .surface, "hover": .surface, "accentText": .accentTile,
        "onAccentFill": .accentFill, "addedText": .diffAdded, "removedText": .diffRemoved,
    ]

    /// A tinted surface: a card, a badge or a banner filled with a translucent color over what it lies on.
    public enum Tint: Sendable, CaseIterable {
        case removed, added, danger, accent, warning, success, border

        /// The alpha the app paints the tint with.
        public var alpha: Double {
            switch self {
            case .removed: 0.5
            case .added: 0.5
            case .danger: 0.14
            case .accent: 0.12
            case .warning, .success: 0.16
            case .border: 0.35
            }
        }
    }

    /// The palette of a tinted surface: the tint (``Tint``) composed over the background of the place the surface
    /// lies in (the part, the page), and the foregrounds worked out for that one color by the rule of the parts. The
    /// surface draws that color itself (`tintedSurface`), no card puts the colors together by hand.
    public func onTint(_ tint: Tint, alpha: Double? = nil) -> ThemePalette {
        // Always the palette of the color the surface paints, also when the tint equals what it lies on (a black
        // panel with a black "removed" tint): the palette of the place would carry the page background.
        let found = tintForegrounds(tint, alpha: alpha)
        let page = scoped(to: .page)
        var palette = page
        palette.apply(found)
        palette.background = found.background.color
        palette.base = found.background
        palette.origin = .palette(page)
        return palette.resolvingTiles(for: .page)
    }

    /// The foregrounds on a tint composed over the background of this palette. `background` is the color the
    /// surface paints.
    func tintForegrounds(_ tint: Tint, alpha: Double? = nil) -> Foregrounds {
        let page = scoped(to: .page)
        let opacity = alpha ?? tint.alpha
        let source: RGBA
        switch tint {
        case .removed: source = page.resolved[.diffRemovedBG]
        case .added: source = page.resolved[.diffAddedBG]
        case .danger: source = Self.dangerRGBA(dark: page.isDark, text: false)
        case .accent: source = page.resolved[.accent]
        case .warning:
            source =
                page.isDark ? RGBA(red8: 0xF0, green8: 0xA1, blue8: 0x3A) : RGBA(red8: 0xE8, green8: 0x92, blue8: 0x0E)
        case .success:
            source =
                page.isDark ? RGBA(red8: 0x3D, green8: 0xC8, blue8: 0x78) : RGBA(red8: 0x22, green8: 0xA3, blue8: 0x55)
        case .border: source = page.resolved[.border]
        }
        let color = source.withAlpha(source.alpha * opacity).composited(over: base)
        return page.foregrounds(onOpaque: color, ownHover: false)
    }

    /// The tint as a color over `base`, the way the app paints it (for the tests of the old, hand made mixes).
    func tintColor(_ tint: Tint, alpha: Double? = nil) -> RGBA { tintForegrounds(tint, alpha: alpha).background }

    /// The least contrast of a border or a hairline on its background (not a text, just to be seen).
    static let lineContrast = 1.5

    /// The state colors of text and icons on `background` (4.5 : 1): the green the theme gave its added lines when
    /// it reads there, then the green and the amber of the appearance, then the ones of the other appearance, then
    /// `fallback`. The diff colors are made for the diff background only, so they are never used as they are.
    static func statusColors(
        dark: Bool, tokens: ResolvedTokens, over grounds: [RGBA], fallback: RGBA
    ) -> (success: RGBA, warning: RGBA) {
        func pick(_ candidates: [RGBA]) -> RGBA {
            resolveForeground(on: grounds, candidates: candidates + [fallback])
        }
        func green(_ dark: Bool) -> RGBA {
            dark ? RGBA(red8: 0x7D, green8: 0xD9, blue8: 0x9E) : RGBA(red8: 0x1E, green8: 0x6B, blue8: 0x3A)
        }
        func amber(_ dark: Bool) -> RGBA {
            dark ? RGBA(red8: 0xF6, green8: 0xC5, blue8: 0x7E) : RGBA(red8: 0x8A, green8: 0x52, blue8: 0x00)
        }
        return (
            success: pick([tokens[.diffAddedFG], green(dark), green(!dark)]),
            warning: pick([amber(dark), amber(!dark)])
        )
    }

    static func dangerRGBA(dark: Bool, text: Bool) -> RGBA {
        switch (dark, text) {
        case (true, false): RGBA(red8: 0xF0, green8: 0x6A, blue8: 0x5C)
        case (false, false): RGBA(red8: 0xD9, green8: 0x4A, blue8: 0x38)
        case (true, true): RGBA(red8: 0xFF, green8: 0x8A, blue8: 0x7A)
        case (false, true): RGBA(red8: 0xB2, green8: 0x38, blue8: 0x2A)
        }
    }

    /// The red of the appearance when it reads on the background, otherwise the red of the other appearance, or
    /// the foreground of the part when neither reads.
    private static func readableDanger(
        dark: Bool, minimum: Double, over grounds: [RGBA], text: Bool, else fallback: RGBA
    ) -> RGBA {
        let own = dangerRGBA(dark: dark, text: text)
        let other = dangerRGBA(dark: !dark, text: text)
        if worstRatio(own, on: grounds) >= minimum { return own }
        if worstRatio(other, on: grounds) >= minimum { return other }
        // Neither red reads on this bar (a mid-gray one): the foreground of the part does.
        return fallback
    }

    /// The colors of the tokens the views read directly (`parts`), after the rule: the ones the theme did not set
    /// fall back to general tokens that know nothing of the background of the part, so they are checked too. A color
    /// that holds is kept, whether the theme set it or not.
    enum PartKey: String, CaseIterable {
        case treeFolder, treeFile, treeIcon, noteBarText, inspectorTabIcon, inspectorTabIconActive, statusBarIcon
    }

    func adjustedParts(for area: Area, _ found: Foregrounds) -> [PartKey: RGBA] {
        let bar = found.grounds
        // A translucent color is measured as it is drawn: over the background it lies on.
        func ratio(_ color: RGBA, over grounds: [RGBA]) -> Double { Self.worstRatio(color, on: grounds) }
        func holding(_ color: RGBA, _ minimum: Double, over base: [RGBA], else other: RGBA) -> RGBA {
            ratio(color, over: base) >= minimum ? color : other
        }
        func icon(_ color: RGBA) -> RGBA {
            ratio(color, over: bar) >= Contrast.aaLargeText ? color : found.muted
        }
        let tokens = resolved
        switch area {
        case .sidebar:
            return [
                .treeFolder: holding(tokens[.treeFolder], Contrast.aaNormalText, over: bar, else: found.text),
                .treeFile: holding(tokens[.treeFile], Contrast.aaNormalText, over: bar, else: found.text),
                .treeIcon: icon(tokens[.treeIcon]),
            ]
        case .noteBar:
            return [.noteBarText: holding(tokens[.noteBarFG], Contrast.aaNormalText, over: bar, else: found.text)]
        case .inspector:
            return [
                .inspectorTabIcon: icon(tokens[.inspectorTabIcon])
            ]
        case .statusBar:
            return [.statusBarIcon: icon(tokens[.statusBarIcon])]
        case .toolbar, .rail, .tabBar, .activeTab, .page:
            return [:]
        }
    }

    mutating func applyParts(_ adjusted: [PartKey: RGBA]) {
        for (key, color) in adjusted {
            switch key {
            case .treeFolder:
                parts.treeFolder = color.color
                members.treeFolder = color
            case .treeFile:
                parts.treeFile = color.color
                members.treeFile = color
            case .treeIcon:
                parts.treeIcon = color.color
                members.treeIcon = color
            case .noteBarText:
                parts.noteBarText = color.color
                members.noteBarText = color
            case .inspectorTabIcon:
                parts.inspectorTabIcon = color.color
                members.inspectorTabIcon = color
            case .inspectorTabIconActive:
                parts.inspectorTabIconActive = color.color
                members.inspectorTabIconActive = color
            case .statusBarIcon:
                parts.statusBarIcon = color.color
                members.statusBarIcon = color
            }
        }
    }

    /// The palette of a part names the color the part paints: the composed one, not the translucent token.
    mutating func paintAreaBackground(of area: Area) {
        switch area {
        case .toolbar, .rail, .sidebar, .tabBar, .statusBar: chrome = areaBackground
        case .activeTab, .noteBar: background = areaBackground
        case .inspector, .page: break
        }
    }

    mutating func apply(_ foregrounds: Foregrounds) {
        text = foregrounds.text.color
        muted = foregrounds.muted.color
        hover = foregrounds.hover.color
        accent = foregrounds.accent.color
        accentFill = foregrounds.accentFill.color
        onAccentFill = foregrounds.onAccentFill.color
        accentText = foregrounds.accentText.color
        accentSoft = foregrounds.selection.color
        danger = foregrounds.danger.color
        dangerText = foregrounds.dangerText.color
        success = foregrounds.success.color
        warning = foregrounds.warning.color
        statusRGBA = ["success": foregrounds.success, "warning": foregrounds.warning]
        members.text = foregrounds.text
        members.muted = foregrounds.muted
        members.faint = foregrounds.faint
        members.accent = foregrounds.accent
        members.danger = foregrounds.danger
        members.dangerText = foregrounds.dangerText
        members.success = foregrounds.success
        members.warning = foregrounds.warning
        members.accentText = foregrounds.accentText
        members.hoverTile = foregrounds.hover
        members.selectionTile = foregrounds.selection
        faint = foregrounds.faint.color
        border = foregrounds.border.color
        hairline = foregrounds.hairline.color
    }
}
