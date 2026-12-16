import SwiftUI
import ThemeKit

#if canImport(AppKit)
import AppKit
#elseif canImport(UIKit)
import UIKit
#endif

/// The colors of the window around the editor (bars, lists, sidebar, chips), taken from the tokens of the active
/// theme (docs/14), so that the app follows the theme, the accent and the dark appearance. The values of the
/// default theme are the ones of the design (docs/09, `docs/design/hlavni-okno.html`). Shared by the Mac and the
/// iOS app.
public struct ThemePalette: Equatable, Sendable {
    /// The editor and the active tab.
    public var background: Color
    /// Bars and the sidebar.
    public var chrome: Color
    public var border: Color
    public var text: Color
    public var muted: Color
    /// Markers and chevrons.
    public var faint: Color
    public var accent: Color
    /// The fill of a primary button, and the color of its label on it. Not the accent as a foreground: on a surface
    /// of the accent's own color the fill has to stay visible and the label readable.
    public var accentFill: Color
    public var onAccentFill: Color
    /// Background of the selected row and of chips.
    public var accentSoft: Color
    /// Text on ``accentSoft``.
    public var accentText: Color
    /// The font of the window (`fonts.ui` of the theme): `system` or the name of an installed family.
    public var uiFont: String
    /// The priority of a task (`!!`) and a tag (`#tag`) in a list of tasks.
    public var priority: Color
    public var tag: Color
    /// Overdue tasks.
    public var danger: Color
    public var dangerText: Color
    /// The diff of a proposal of the agent (docs/09): added and removed lines.
    public var addedBackground: Color
    public var addedText: Color
    public var removedBackground: Color
    public var removedText: Color
    /// A hairline between the parts of the window (`divider`).
    public var hairline: Color
    /// Hover background of buttons and rows (`hover.bg`).
    public var hover: Color
    /// The colors of the parts of the window that the general fields above do not cover (docs/14).
    public var parts: Parts

    /// The tokens of the parts of the window (docs/14, "Tokeny částí okna"), resolved with their fallbacks.
    public struct Parts: Equatable, Sendable {
        public var railBackground: Color
        public var sidebarBackground: Color
        public var treeFolder: Color
        public var treeFile: Color
        /// The color of a dimmed folder, only when the theme sets `tree.dimFolder` itself; without it a dimmed row is
        /// the usual row at 55 % opacity.
        public var treeDimFolder: Color?
        public var treeIcon: Color
        public var tabActiveIndicator: Color
        /// The path in the bar of the note (its icons are the `muted` color of the bar).
        public var noteBarText: Color
        /// Translucent in the default (the chrome at half strength): paint it over ``ThemePalette/background``.
        public var inspectorBackground: Color
        public var inspectorTabIcon: Color
        public var inspectorTabIconActive: Color
        public var agentUserBackground: Color
        public var agentUserText: Color
        public var agentComposerBackground: Color
        public var agentComposerBorder: Color
        public var statusBarIcon: Color
    }

    /// The parts of the window that have their own tokens (docs/14).
    public enum Area: Sendable {
        /// The vertical bar of icons on the left.
        case rail
        /// The sidebar with its header, tree and footer.
        case sidebar
        /// The bar of the tabs.
        case tabBar
        /// The active tab.
        case activeTab
        /// The bar of the note with the path and the buttons.
        case noteBar
        /// The panel on the right.
        case inspector
        /// The status bar.
        case statusBar
        /// A surface that draws its own background (a card, a popover, a diff): the colors of the page, the
        /// general palette, whatever part of the window it lies in.
        case page
    }

    /// The palette a part was derived from, so that ``Area/page`` is always the original palette of the theme and
    /// never a palette put together from the fields of a part. Never compared: a part equals its parent in what it
    /// draws.
    private indirect enum Origin: Equatable, Sendable {
        case itself
        case palette(ThemePalette)

        static func == (lhs: Origin, rhs: Origin) -> Bool { true }
    }

    public init(_ active: ActiveTheme) {
        let accentColor = active.accent
        var tokens =
            active.theme.resolved(active.appearance, accent: accentColor)
            ?? Theme.note62.resolved(.light, accent: accentColor) ?? Self.fallbackTokens
        // Option `tintedChrome` (with `chromeAmount`): the accent mixed into the bars and the sidebar. The bars whose
        // own token the theme does not set follow it.
        let chromeRGBA = Self.chromeColor(tokens, options: active.options)
        if chromeRGBA != tokens[.chrome] {
            tokens =
                active.theme.resolved(active.appearance, accent: accentColor, fallbackChrome: chromeRGBA) ?? tokens
        }
        background = tokens[.background].color
        chrome = chromeRGBA.color
        border = tokens[.border].color
        text = tokens[.text].color
        muted = tokens[.textMuted].color
        faint = tokens[.syntaxMarker].color
        accent = tokens[.accent].color
        accentFill = tokens[.accent].color
        onAccentFill = .white
        accentSoft = tokens[.dateBG].color
        accentText = tokens[.dateFG].color
        uiFont = active.theme.fonts.ui
        priority = tokens[.syntaxPriority].color
        tag = tokens[.tagFG].color
        let dark = active.appearance == .dark
        danger = dark ? Color(red8: 0xF0, 0x6A, 0x5C) : Color(red8: 0xD9, 0x4A, 0x38)
        dangerText = dark ? Color(red8: 0xFF, 0x8A, 0x7A) : Color(red8: 0xB2, 0x38, 0x2A)
        addedBackground = tokens[.diffAddedBG].color
        addedText = tokens[.diffAddedFG].color
        removedBackground = tokens[.diffRemovedBG].color
        removedText = tokens[.diffRemovedFG].color
        hairline = tokens[.divider].color
        hover = tokens[.hoverBG].color
        parts = Parts(
            railBackground: tokens[.railBG].color, sidebarBackground: tokens[.sidebarBG].color,
            treeFolder: tokens[.treeFolder].color, treeFile: tokens[.treeFile].color,
            treeDimFolder: active.theme.defines(.treeDimFolder, in: active.appearance)
                ? tokens[.treeDimFolder].color : nil,
            treeIcon: tokens[.treeIcon].color, tabActiveIndicator: tokens[.tabActiveIndicator].color,
            noteBarText: tokens[.noteBarFG].color, inspectorBackground: tokens[.inspectorBG].color,
            inspectorTabIcon: tokens[.inspectorTabIcon].color,
            inspectorTabIconActive: tokens[.inspectorTabIconActive].color,
            agentUserBackground: tokens[.agentUserBG].color, agentUserText: tokens[.agentUserFG].color,
            agentComposerBackground: tokens[.agentComposerBG].color,
            agentComposerBorder: tokens[.agentComposerBorder].color, statusBarIcon: tokens[.statusBarIcon].color)
        areas = Areas(tokens)
        origin = .itself
        resolved = tokens
        defined = Set(ColorToken.allCases.filter { active.theme.defines($0, in: active.appearance) })
        isDark = dark
    }

    /// The palette of a part of the window: the general colors replaced by the tokens of the part (docs/14). A theme
    /// that sets none of them gets the same palette back.
    public func scoped(to area: Area) -> ThemePalette {
        var palette = self
        let colors = areas
        if area == .page {
            if case .palette(let original) = origin { return original }
            return self
        }
        if case .itself = origin { palette.origin = .palette(self) }
        switch area {
        case .rail:
            palette.chrome = colors.railBackground
            palette.muted = colors.railIcon
            palette.accentText = colors.railIconActive
            palette.accentSoft = colors.railActive
        case .sidebar:
            palette.chrome = colors.sidebarBackground
            palette.text = colors.sidebarText
            palette.muted = colors.sidebarMuted
            palette.accentSoft = colors.selectionBackground
            palette.accentText = colors.selectionText
        case .tabBar:
            palette.chrome = colors.tabBarBackground
            palette.muted = colors.tabBarText
        case .activeTab:
            palette.background = colors.tabActiveBackground
            palette.text = colors.tabActiveText
        case .noteBar:
            palette.background = colors.noteBarBackground
            palette.muted = colors.noteBarIcon
        case .inspector:
            palette.text = colors.inspectorText
            palette.accentSoft = colors.selectionBackground
            palette.accentText = colors.selectionText
        case .statusBar:
            palette.chrome = colors.statusBarBackground
            palette.muted = colors.statusBarText
            palette.hairline = colors.statusBarBorder
        case .page:
            break
        }
        if let foregrounds = foregrounds(for: area) {
            palette.apply(foregrounds)
            palette.applyParts(adjustedParts(for: area, foregrounds))
        }
        return palette
    }

    /// The colors the areas replace (see ``scoped(to:)``), kept apart from the public fields.
    private struct Areas: Equatable, Sendable {
        var railBackground: Color
        var railIcon: Color
        var railIconActive: Color
        var railActive: Color
        var sidebarBackground: Color
        var sidebarText: Color
        var sidebarMuted: Color
        var selectionBackground: Color
        var selectionText: Color
        var tabBarBackground: Color
        var tabBarText: Color
        var tabActiveBackground: Color
        var tabActiveText: Color
        var noteBarBackground: Color
        var noteBarIcon: Color
        var inspectorText: Color
        var statusBarBackground: Color
        var statusBarText: Color
        var statusBarBorder: Color

        init(_ tokens: ResolvedTokens) {
            railBackground = tokens[.railBG].color
            railIcon = tokens[.railIcon].color
            railIconActive = tokens[.railIconActive].color
            railActive = tokens[.railActiveBG].color
            sidebarBackground = tokens[.sidebarBG].color
            sidebarText = tokens[.sidebarFG].color
            sidebarMuted = tokens[.sidebarMuted].color
            selectionBackground = tokens[.treeSelectionBG].color
            selectionText = tokens[.treeSelectionFG].color
            tabBarBackground = tokens[.tabBarBG].color
            tabBarText = tokens[.tabBarFG].color
            tabActiveBackground = tokens[.tabActiveBG].color
            tabActiveText = tokens[.tabActiveFG].color
            noteBarBackground = tokens[.noteBarBG].color
            noteBarIcon = tokens[.noteBarIcon].color
            inspectorText = tokens[.inspectorFG].color
            statusBarBackground = tokens[.statusBarBG].color
            statusBarText = tokens[.statusBarFG].color
            statusBarBorder = tokens[.statusBarBorder].color
        }
    }
    private var areas: Areas
    private var origin: Origin
    private var resolved: ResolvedTokens
    private var defined: Set<ColorToken>
    private var isDark: Bool

    /// The color of the bars and the sidebar: the token, with the accent mixed in when the option is on.
    private static func chromeColor(_ tokens: ResolvedTokens, options: [String: OptionValue]) -> RGBA {
        guard case .bool(true)? = options["tintedChrome"], case .number(let amount)? = options["chromeAmount"] else {
            return tokens[.chrome]
        }
        return tokens[.accent].withAlpha(min(max(amount, 0), 1)).composited(over: tokens[.chrome])
    }

    public static let fallback = ThemePalette(
        ActiveTheme(theme: .note62, appearance: .light, accent: nil, options: [:]))

    private static var fallbackTokens: ResolvedTokens {
        Theme.note62.resolved(.light) ?? { preconditionFailure("The built-in theme has no light appearance") }()
    }

    /// The font of the window at `size`: the one the theme names when the system has it, otherwise the system font.
    public func font(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        switch uiFont {
        case "system-mono": return .system(size: size, weight: weight, design: .monospaced)
        case "system-serif": return .system(size: size, weight: weight, design: .serif)
        case "system": return .system(size: size, weight: weight)
        default:
            return Self.isInstalled(uiFont, size: size)
                ? .custom(uiFont, size: size).weight(weight) : .system(size: size, weight: weight)
        }
    }

    private static func isInstalled(_ family: String, size: CGFloat) -> Bool {
        #if canImport(AppKit)
        NSFont(name: family, size: size) != nil || NSFontManager.shared.availableFontFamilies.contains(family)
        #else
        UIFont(name: family, size: size) != nil || !UIFont.fontNames(forFamilyName: family).isEmpty
        #endif
    }

    /// Field and segmented control backgrounds.
    public var control: Color { text.opacity(0.08) }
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
    }

    private struct AreaSpec {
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
        /// A part whose own background is no longer the frame always gets its own hover tile.
        var alwaysOwnHover = false
        /// The hairline of the part when it is not the general `divider`.
        var hairline: RGBA?
    }

    private func spec(for area: Area) -> AreaSpec? {
        let tokens = resolved
        switch area {
        case .rail:
            return AreaSpec(
                background: tokens[.railBG], foreground: tokens[.railIcon], text: tokens[.text],
                muted: tokens[.railIcon],
                own: [.railBG, .railIcon, .railIconActive, .railActiveBG], selectedText: tokens[.railIconActive],
                selectedTile: tokens[.railActiveBG], selectedMinimum: Contrast.aaLargeText)
        case .sidebar:
            return AreaSpec(
                background: tokens[.sidebarBG], foreground: tokens[.sidebarFG], text: tokens[.sidebarFG],
                muted: tokens[.sidebarMuted],
                own: [.sidebarBG, .sidebarFG, .sidebarMuted], selectedText: tokens[.treeSelectionFG],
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
                selectedMinimum: Contrast.aaNormalText, alwaysOwnHover: true,
                hairline: tokens[.statusBarBorder])
        case .page:
            return nil
        }
    }

    /// The foregrounds of a part, or `nil` when the theme sets neither its background nor its foreground.
    func foregrounds(for area: Area) -> Foregrounds? {
        guard let part = spec(for: area) else { return nil }
        guard part.own.contains(where: { defined.contains($0) }) else { return nil }
        return derive(part)
    }

    /// The foregrounds that hold their contrast on the background of `part`, the colors the palette already has
    /// kept when they hold.
    private func derive(_ part: AreaSpec) -> Foregrounds {
        let page = resolved[.background].withAlpha(1)
        let background = part.background.composited(over: page)
        let foreground = part.foreground
        func ratio(_ color: RGBA, over base: RGBA = background) -> Double {
            Contrast.ratio(foreground: color, background: base, over: base)
        }
        func faded(_ amount: Double) -> RGBA { foreground.withAlpha(amount).composited(over: background) }
        // The tile of the part itself: 10 % of the foreground, less when that would take the text below its contrast
        // (a mid-gray background, where the text has only a little to spare).
        let ownTiles = [0.10, 0.06, 0.03].map { foreground.withAlpha($0) }
        let ownHover =
            ownTiles.first { ratio(foreground, over: $0.composited(over: background)) >= Contrast.aaNormalText }
            ?? ownTiles[2]
        let hover = defined.contains(.hoverBG) && !part.alwaysOwnHover ? resolved[.hoverBG] : ownHover
        let underPointer = hover.composited(over: background)
        let text =
            [part.text, foreground].first {
                ratio($0) >= Contrast.aaNormalText && ratio($0, over: underPointer) >= Contrast.aaNormalText
            } ?? foreground
        // The muted color must read on the bar (3 : 1); the tile under the pointer is only a faint tint.
        let muted =
            [part.muted, faded(0.7), faded(0.85)].first {
                ratio($0) >= Contrast.aaLargeText
            } ?? foreground
        let accent = resolved[.accent]
        let tile = part.selectedTile.composited(over: background)
        let selectionHolds = ratio(part.selectedText, over: tile) >= part.selectedMinimum
        let ownSelection = part.alwaysOwnHover || !selectionHolds
        let fill = [accent, foreground].first { ratio($0) >= Contrast.aaLargeText } ?? foreground
        let fillBase = fill.composited(over: background)
        let labels = [RGBA.white, RGBA.black]
        let onFill =
            labels.first { Contrast.ratio($0, fillBase) >= Contrast.aaNormalText }
            ?? labels.max { Contrast.ratio($0, fillBase) < Contrast.ratio($1, fillBase) } ?? .white
        let danger = Self.readableDanger(
            dark: isDark, minimum: Contrast.aaLargeText, over: background, text: false, else: foreground)
        let dangerText = Self.readableDanger(
            dark: isDark, minimum: Contrast.aaNormalText, over: background, text: true, else: foreground)
        let hairlineOriginal = part.hairline ?? resolved[.divider]
        func visible(_ line: RGBA) -> RGBA {
            ratio(line) >= Self.lineContrast ? line : foreground.withAlpha(0.25).composited(over: background)
        }
        return Foregrounds(
            background: background, text: text, muted: muted, hover: hover,
            faint: ratio(resolved[.syntaxMarker]) >= Contrast.aaLargeText ? resolved[.syntaxMarker] : muted,
            border: visible(resolved[.border]), hairline: visible(hairlineOriginal),
            accent: ratio(accent) >= Contrast.aaLargeText ? accent : foreground, accentFill: fill, onAccentFill: onFill,
            accentText: ownSelection ? foreground : part.selectedText,
            selection: ownSelection ? foreground.withAlpha(0.12) : part.selectedTile, danger: danger,
            dangerText: dangerText)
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
        // A surface is derived from the page like a part is: the page palette inside it is the original one.
        palette.origin = .palette(page)
        return palette
    }

    /// Whether the theme colors the part (sets its background or foreground), so that the palette of the part differs
    /// from the general one.
    public func isColored(_ area: Area) -> Bool { foregrounds(for: area) != nil }

    /// The foregrounds on the surface `token`, or `nil` over the page background itself. Call on the page palette.
    func surfaceForegrounds(_ token: ColorToken) -> Foregrounds? {
        let pageBackground = resolved[.background].withAlpha(1)
        let color = resolved[token].composited(over: pageBackground)
        if color == pageBackground { return nil }
        let candidates = [resolved[.text], RGBA.black, RGBA.white]
        let foreground = candidates.max { Contrast.ratio($0, color) < Contrast.ratio($1, color) } ?? resolved[.text]
        return derive(
            AreaSpec(
                background: color, foreground: foreground, text: resolved[.text], muted: resolved[.textMuted],
                own: [], selectedText: resolved[.dateFG], selectedTile: resolved[.dateBG],
                selectedMinimum: Contrast.aaNormalText, alwaysOwnHover: true))
    }

    /// The least contrast of a border or a hairline on its background (not a text, just to be seen).
    static let lineContrast = 1.5

    private static func dangerRGBA(dark: Bool, text: Bool) -> RGBA {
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
        dark: Bool, minimum: Double, over background: RGBA, text: Bool, else fallback: RGBA
    ) -> RGBA {
        let own = dangerRGBA(dark: dark, text: text)
        let other = dangerRGBA(dark: !dark, text: text)
        if Contrast.ratio(own, background) >= minimum { return own }
        if Contrast.ratio(other, background) >= minimum { return other }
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
        let bar = found.background
        // A translucent color is measured as it is drawn: over the background it lies on.
        func ratio(_ color: RGBA, over base: RGBA) -> Double {
            Contrast.ratio(foreground: color, background: base, over: base)
        }
        func holding(_ color: RGBA, _ minimum: Double, over base: RGBA, else other: RGBA) -> RGBA {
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
            let tile = found.selection.composited(over: bar)
            return [
                .inspectorTabIcon: icon(tokens[.inspectorTabIcon]),
                .inspectorTabIconActive: holding(
                    tokens[.inspectorTabIconActive], Contrast.aaLargeText, over: tile, else: found.accentText),
            ]
        case .statusBar:
            return [.statusBarIcon: icon(tokens[.statusBarIcon])]
        case .rail, .tabBar, .activeTab, .page:
            return [:]
        }
    }

    private mutating func applyParts(_ adjusted: [PartKey: RGBA]) {
        for (key, color) in adjusted {
            switch key {
            case .treeFolder: parts.treeFolder = color.color
            case .treeFile: parts.treeFile = color.color
            case .treeIcon: parts.treeIcon = color.color
            case .noteBarText: parts.noteBarText = color.color
            case .inspectorTabIcon: parts.inspectorTabIcon = color.color
            case .inspectorTabIconActive: parts.inspectorTabIconActive = color.color
            case .statusBarIcon: parts.statusBarIcon = color.color
            }
        }
    }

    private mutating func apply(_ foregrounds: Foregrounds) {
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
        faint = foregrounds.faint.color
        border = foregrounds.border.color
        hairline = foregrounds.hairline.color
    }
}

extension Color {
    fileprivate init(red8 red: Int, _ green: Int, _ blue: Int) {
        self.init(.sRGB, red: Double(red) / 255, green: Double(green) / 255, blue: Double(blue) / 255, opacity: 1)
    }
}

extension EnvironmentValues {
    /// The palette of the window (set by the app from the active theme).
    @Entry public var themePalette = ThemePalette.fallback
}
