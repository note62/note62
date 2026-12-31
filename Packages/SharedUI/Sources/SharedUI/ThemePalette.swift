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
    /// The text and the dot of a chip on accentSoft (#1036): the accent itself, so that the chip is one color; the
    /// text of the soft accent only where the accent would not read on the tile.
    public var accentChipForeground: Color {
        let tile = members.selectionTile.composited(over: base)
        let accent = members.accent
        return
            (Contrast.ratio(foreground: accent, background: tile, over: tile) >= Contrast.aaNormalText
            ? accent : members.accentText).color
    }
    /// The font of the window (`fonts.ui` of the theme): `system` or the name of an installed family.
    public var uiFont: String
    /// The priority of a task (`!!`) and a tag (`#tag`) in a list of tasks.
    public var priority: Color
    public var tag: Color
    /// Overdue tasks.
    public var danger: Color
    public var dangerText: Color
    /// The state colors of text and icons ("done", "attention"), worked out against the background they lie on:
    /// the page, a part, a surface or a tint. Use these, never a color of the diff, for such a mark.
    public var success: Color
    public var warning: Color
    /// The diff of a proposal of the agent (docs/09): added and removed lines.
    public var addedBackground: Color
    public var addedText: Color
    public var removedBackground: Color
    public var removedText: Color
    /// A hairline in a part, made visible on the background of the part when the theme's `divider` is too faint
    /// there (an outline of a tab, for example). A divider between parts or rows uses ``divider``, not this.
    public var hairline: Color
    /// The theme's `divider` token as it is: the color of every divider of the window (`ThinDivider`, #944). It
    /// stays the same in every part (`scoped(to:)` keeps it), so all dividers look like the one beside the ribbon.
    public private(set) var divider: Color
    /// Hover background of buttons and rows (`hover.bg`).
    public var hover: Color
    /// The measures and shapes of the theme (docs/14), the same in every part.
    public internal(set) var style: ThemeStyle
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
    public enum Area: Sendable, CaseIterable {
        /// The top bar over the rail and the header of the sidebar (one color across both).
        case toolbar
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
    /// The color a palette lies on. Not compared: a part equals its parent in what it draws.
    struct Base: Equatable, Sendable {
        var color: RGBA

        static func == (lhs: Base, rhs: Base) -> Bool { true }
    }

    var base: RGBA {
        get { baseColor.color }
        set { baseColor.color = newValue }
    }

    /// The opaque color the content of this palette is painted on: the composed background of the part, the surface
    /// or the tint the palette was worked out for. A part draws exactly this, never its translucent token, so the
    /// foregrounds read wherever the view ends up (a floating panel, an overlay, a popover).
    public var areaBackground: Color { base.color }

    /// The schema of the theme: only from version 2 on the panel of the iPad has the colors `inspector.*`.
    private(set) var schemaVersion = 1

    /// Whether the part of this palette is filled with a gradient (see ``fill(of:inside:)``).
    public private(set) var paintsGradient = false
    /// The composed colors of that gradient from the top to the bottom; empty without one.
    private(set) var paintedGrounds: [RGBA] = []

    indirect enum Origin: Equatable, Sendable {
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
        // The label is chosen against the fill as it is really drawn: the accent composed over the background.
        onAccentFill =
            Self.resolveForeground(
                on: tokens[.accent].composited(over: tokens[.background].withAlpha(1)), candidates: [.white]
            ).color
        accentSoft = tokens[.dateBG].color
        accentText = tokens[.dateFG].color
        uiFont = active.theme.fonts.ui
        style = active.theme.style
        schemaVersion = active.theme.schemaVersion
        priority = tokens[.syntaxPriority].color
        tag = tokens[.tagFG].color
        let dark = active.appearance == .dark
        danger = tokens[.stateDanger].color
        dangerText = tokens[.stateDangerText].color
        let statusColors = Self.statusColors(
            tokens: tokens, over: [tokens[.background].withAlpha(1)], fallback: tokens[.text])
        success = statusColors.success.color
        warning = statusColors.warning.color
        statusRGBA = ["success": statusColors.success, "warning": statusColors.warning]
        members = Self.members(of: tokens)
        // The soft accent text is a pair with the chip it is drawn on (`date.bg`): the theme's color when it reads
        // there, otherwise the one that does.
        let chip = tokens[.dateBG].composited(over: tokens[.background].withAlpha(1))
        members.accentText = Self.resolveForeground(on: chip, candidates: [tokens[.dateFG]])
        accentText = members.accentText.color
        addedBackground = tokens[.diffAddedBG].color
        addedText = tokens[.diffAddedFG].color
        removedBackground = tokens[.diffRemovedBG].color
        removedText = tokens[.diffRemovedFG].color
        hairline = tokens[.divider].color
        divider = tokens[.divider].color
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
        baseColor = Base(color: tokens[.background].withAlpha(1))
        origin = .itself
        resolved = tokens
        defined = Set(ColorToken.allCases.filter { active.theme.defines($0, in: active.appearance) })
        isDark = dark
        self = resolvingTiles(for: nil)
    }

    /// The palette of a part of the window: the general colors replaced by the tokens of the part (docs/14). A theme
    /// that sets none of them gets the same palette back.
    ///
    /// - Parameter frame: the palette of the frame of the window, when this palette is not it (the page of a note
    ///   surface with its own look): what a part is physically drawn over (see ``Area/parent``) is composed from
    ///   its colors.
    public func scoped(to area: Area, over frame: ThemePalette? = nil) -> ThemePalette {
        let frame = frame ?? self
        var palette = self
        let colors = areas
        if area == .page {
            if case .palette(let original) = origin { return original }
            return self
        }
        if case .itself = origin { palette.origin = .palette(self) }
        if let part = spec(for: area) {
            palette.base = part.background.composited(over: frame.parentBackground(of: area))
        }
        switch area {
        case .toolbar:
            palette.chrome = colors.toolbarBackground
            palette.text = colors.sidebarText
            palette.muted = colors.toolbarText
            palette.accentSoft = colors.selectionBackground
            palette.accentText = colors.selectionText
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
        case .page:
            break
        }
        palette.paintsGradient = paintsGradient(in: area)
        palette.paintedGrounds = gradientGrounds(of: area) ?? []
        palette.paintAreaBackground(of: area)
        // The selection of a part that the theme does not color: its own pair (`tree.selection.bg` and `.fg`).
        if let part = spec(for: area) {
            palette.members.selectionTile = part.selectedTile
            palette.members.accentText = part.selectedText
        }
        if let foregrounds = foregrounds(for: area, frame: frame) {
            palette.apply(foregrounds)
            palette.applyParts(adjustedParts(for: area, foregrounds))
        }
        palette.adaptTaskColors(to: area)
        var resolved = palette.resolvingTiles(
            for: area, selectionMinimum: spec(for: area)?.selectedMinimum ?? Contrast.aaNormalText)
        // After the tiles: the icon has to hold on the hover tile that is really painted.
        resolved.keepAccentTreeIconReadable(in: area)
        return resolved
    }

    /// The colors the areas replace (see ``scoped(to:)``), kept apart from the public fields.
    struct Areas: Equatable, Sendable {
        var toolbarBackground: Color
        var toolbarText: Color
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

        init(_ tokens: ResolvedTokens) {
            toolbarBackground = tokens[.toolbarBG].color
            toolbarText = tokens[.toolbarFG].color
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
        }
    }
    var areas: Areas
    var origin: Origin
    /// The opaque color the content of this palette lies on: the background of the page, of the part, of the surface.
    /// A tint (``onTint(_:)``) is composed over it.
    var baseColor: Base
    var resolved: ResolvedTokens
    var defined: Set<ColorToken>
    var isDark: Bool
    /// The color scheme the palette was worked out for: the native controls drawn with its colors (a `List`, a
    /// checkbox) have to be drawn in it too, not in the scheme of the window around (#1000).
    public var colorScheme: ColorScheme { isDark ? .dark : .light }
    /// The state colors as numbers (for the tests); the colors above are the same.
    var statusRGBA: [String: RGBA]
    /// The foregrounds as numbers, with the tiles of the states, and the palettes of the states computed from them.
    var members: Members

    /// ``chrome`` of `active` as numbers, for what draws outside SwiftUI (the editor in a box).
    public static func chromeRGBA(_ active: ActiveTheme) -> RGBA {
        let tokens =
            active.theme.resolved(active.appearance, accent: active.accent)
            ?? Theme.note62.resolved(.light, accent: active.accent) ?? fallbackTokens
        return chromeColor(tokens, options: active.options)
    }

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

extension EnvironmentValues {
    @Entry private var palette = ThemePalette.fallback

    /// The palette of the window (set by the app from the active theme), with the colors of the states in it.
    public var themePalette: ThemePalette {
        get { palette }
        set {
            palette = newValue
            stateColors = newValue.stateColors
            formFieldLook = newValue.formField
        }
    }
}
