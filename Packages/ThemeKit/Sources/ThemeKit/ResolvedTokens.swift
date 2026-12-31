import Foundation

/// The fonts of a theme. A name is a family name or one of the keywords `system` (the UI font), `system-mono`
/// and `system-serif`.
public struct ThemeFonts: Sendable, Equatable {
    public var ui: String
    public var editor: String
    public var preview: String

    public init(ui: String, editor: String, preview: String) {
        self.ui = ui
        self.editor = editor
        self.preview = preview
    }
}

/// All colors of one appearance of a theme, with every reference followed and every mix computed. Complete: there
/// is a color for every `ColorToken`.
public struct ResolvedTokens: Sendable, Equatable {
    public let appearance: Appearance
    private let colors: [ColorToken: RGBA]
    /// Whether highlighted text (`==text==`) is bold (`highlight.bold`).
    public let highlightBold: Bool
    /// The parts of the window painted with a gradient: the one of the sidebar (`sidebar.bg` to `sidebar.bgEnd`) or
    /// their own (`rail.bgEnd`, `inspector.bgEnd`).
    public let gradientAreas: Set<WindowArea>
    /// The measures and shapes of the theme, for what draws from the tokens alone (the editor, its popups).
    public let style: ThemeStyle
    private let own: Set<ColorToken>

    /// Whether the theme sets a token of schema 2 itself. Without it the place keeps the look it had before the token.
    public func sets(_ token: ColorToken) -> Bool { own.contains(token) }

    init(
        appearance: Appearance, colors: [ColorToken: RGBA], highlightBold: Bool,
        gradientAreas: Set<WindowArea> = [], own: Set<ColorToken> = [], style: ThemeStyle = .standard
    ) {
        self.own = own
        self.style = style
        self.gradientAreas = gradientAreas
        self.appearance = appearance
        self.colors = colors
        self.highlightBold = highlightBold
    }

    /// The color of a token.
    public subscript(token: ColorToken) -> RGBA {
        // Complete by construction (the resolver reports a missing token as an error); the fallback is never used.
        colors[token] ?? .black
    }

    /// The same colors for the window of the menu bar when the theme gives it a color of its own (`menuWindow.bg`): that
    /// window is drawn as a sidebar of that one color.
    public var withMenuWindowAsSidebar: ResolvedTokens {
        var colors = colors
        colors[.sidebarBG] = self[.menuWindowBG]
        colors[.sidebarBGEnd] = self[.menuWindowBG]
        return ResolvedTokens(
            appearance: appearance, colors: colors, highlightBold: highlightBold,
            gradientAreas: gradientAreas.subtracting([.sidebar]), own: own, style: style)
    }

    /// Every token of the preview and the editor with its color, in the stable order of `ColorToken.allCases`
    /// (the tokens of the parts of the window are not included, see `windowParts`).
    public var all: [(token: ColorToken, color: RGBA)] {
        ColorToken.previewTokens.map { ($0, self[$0]) }
    }

    /// The tokens of the parts of the window with their colors (`ColorToken.isWindowPart`), in the stable order.
    public var windowParts: [(token: ColorToken, color: RGBA)] {
        ColorToken.allCases.filter(\.isWindowPart).map { ($0, self[$0]) }
    }
}

/// The parts of the window that have a background of their own, and what each is physically drawn over. The one
/// place where that hierarchy is declared: the contrast report and the palette of the app both read it.
public enum WindowArea: Sendable, CaseIterable {
    case toolbar, rail, sidebar, tabBar, activeTab, noteBar, inspector, statusBar

    /// What the part is drawn over: `nil` is the window (the frame), the active tab lies in the bar of the tabs.
    public var parent: WindowArea? {
        switch self {
        case .activeTab: .tabBar
        case .toolbar, .rail, .sidebar, .tabBar, .noteBar, .inspector, .statusBar: nil
        }
    }

    /// The tokens that make the part "colored by the theme": the app then chooses only foregrounds that read on it. Any
    /// other part has the general colors as they are.
    public var ownTokens: Set<ColorToken> {
        switch self {
        // Without its own colors the bar is the header of the sidebar, so it is colored when the sidebar is.
        case .toolbar: [.toolbarBG, .toolbarFG, .sidebarBG, .sidebarBGEnd, .sidebarFG, .sidebarMuted]
        case .rail: [.railBG, .railBGEnd, .railIcon, .railIconActive, .railActiveBG, .sidebarBGEnd]
        case .sidebar: [.sidebarBG, .sidebarBGEnd, .sidebarFG, .sidebarMuted]
        case .tabBar: [.tabBarBG, .tabBarFG]
        case .activeTab: [.tabActiveBG, .tabActiveFG]
        case .noteBar: [.noteBarBG, .noteBarFG, .noteBarIcon]
        case .inspector: [.inspectorBG, .inspectorBGEnd, .inspectorFG]
        case .statusBar: [.statusBarBG, .statusBarFG]
        }
    }

    /// Whether the part is `chrome` when the theme does not color it; the others are the page.
    var showsChrome: Bool { self != .activeTab && self != .noteBar }

    /// The token of the background of the part.
    public var backgroundToken: ColorToken {
        switch self {
        case .toolbar: .toolbarBG
        case .rail: .railBG
        case .sidebar: .sidebarBG
        case .tabBar: .tabBarBG
        case .activeTab: .tabActiveBG
        case .noteBar: .noteBarBG
        case .inspector: .inspectorBG
        case .statusBar: .statusBarBG
        }
    }
}

extension ResolvedTokens {
    /// What `area` is drawn over, opaque: the background of the window, or the composed background of its parent.
    /// `frame` is the tokens of the frame of the window when these are not they (a note surface with its own look).
    public func parentBackground(of area: WindowArea, frame: ResolvedTokens? = nil) -> RGBA {
        let frame = frame ?? self
        if let parent = area.parent { return frame.composedBackground(of: parent) }
        return frame[.background].withAlpha(1)
    }

    /// The background of `area` as it is really drawn: its token composed over its parent, recursively.
    public func composedBackground(of area: WindowArea, frame: ResolvedTokens? = nil) -> RGBA {
        self[area.backgroundToken].composited(over: parentBackground(of: area, frame: frame))
    }

    /// The two ends of the gradient behind `area` as they are drawn, opaque; `nil` for a part without it.
    public func gradientColors(of area: WindowArea, frame: ResolvedTokens? = nil) -> (top: RGBA, bottom: RGBA)? {
        guard gradientAreas.contains(area) else { return nil }
        let parent = parentBackground(of: area, frame: frame)
        let ends: (top: ColorToken, bottom: ColorToken) =
            switch area {
            case .rail: (.railBG, .railBGEnd)
            case .inspector: (.inspectorBG, .inspectorBGEnd)
            default: (.sidebarBG, .sidebarBGEnd)
            }
        return (self[ends.top].composited(over: parent), self[ends.bottom].composited(over: parent))
    }

    /// The color half way down a gradient.
    static func middle(_ top: RGBA, _ bottom: RGBA) -> RGBA {
        RGBA(
            red: (top.red + bottom.red) / 2, green: (top.green + bottom.green) / 2, blue: (top.blue + bottom.blue) / 2,
            alpha: 1)
    }

    /// Every background text of `area` can lie on: its own, or, for the rail and the sidebar with a gradient, both
    /// ends of it and the middle.
    public func backgrounds(of area: WindowArea, frame: ResolvedTokens? = nil) -> [RGBA] {
        // The top bar shows only the top of the gradient, which is its own composed background.
        guard area != .toolbar, let ends = gradientColors(of: area, frame: frame) else {
            return [composedBackground(of: area, frame: frame)]
        }
        return [ends.top, Self.middle(ends.top, ends.bottom), ends.bottom]
    }
}

/// A pair of tokens whose contrast is checked: text (`foreground`) on `background`. The background lies on the
/// window background (`area` nil) or on the part of the window it belongs to.
public struct ContrastPair: Sendable, Hashable {
    public var foreground: ColorToken
    public var background: ColorToken
    /// The minimum ratio: 4.5 for text, 3 for large text and interface elements.
    public var minimum: Double
    /// The part of the window the pair is drawn in, or `nil` for the page. Its composed background is what a
    /// translucent `background` is painted over (a selected row lies on the sidebar, not on the page), or the
    /// background itself when `background` is the token of the part.
    public var area: WindowArea?
    /// The token `background` is painted over when that is neither the page nor a part of the window (the active item
    /// lies on the bottom bar of the iPhone).
    public var under: ColorToken?

    public init(
        _ foreground: ColorToken, on background: ColorToken, in area: WindowArea? = nil, over under: ColorToken? = nil,
        minimum: Double = Contrast.aaNormalText
    ) {
        self.under = under
        self.foreground = foreground
        self.background = background
        self.area = area
        self.minimum = minimum
    }

    /// The pairs that a theme should keep readable: text on the window, sidebar and selection, the chips, code
    /// and every color of the syntax highlighting on the window background, and the text of the parts of the
    /// window (`windowParts`).
    public static let standard: [ContrastPair] = base + windowParts

    /// The text and the icons of the parts of the window on their backgrounds (icons at 3 : 1, interface elements). The ones that are quiet by design
    /// (the dimmed folders, the icons of the tree) are not here.
    public static let windowParts: [ContrastPair] = [
        ContrastPair(.sidebarFG, on: .sidebarBG, in: .sidebar),
        ContrastPair(.sidebarMuted, on: .sidebarBG, in: .sidebar),
        ContrastPair(.treeFolder, on: .sidebarBG, in: .sidebar), ContrastPair(.treeFile, on: .sidebarBG, in: .sidebar),
        ContrastPair(.treeSelectionFG, on: .treeSelectionBG, in: .sidebar),
        ContrastPair(.toolbarFG, on: .toolbarBG, in: .toolbar, minimum: Contrast.aaLargeText),
        ContrastPair(.railIcon, on: .railBG, in: .rail, minimum: Contrast.aaLargeText),
        ContrastPair(.railIconActive, on: .railActiveBG, in: .rail, minimum: Contrast.aaLargeText),
        ContrastPair(.tabBarFG, on: .tabBarBG, in: .tabBar),
        ContrastPair(.tabActiveFG, on: .tabActiveBG, in: .activeTab),
        ContrastPair(.noteBarFG, on: .noteBarBG, in: .noteBar),
        ContrastPair(.noteBarIcon, on: .noteBarBG, in: .noteBar, minimum: Contrast.aaLargeText),
        ContrastPair(.inspectorFG, on: .inspectorBG, in: .inspector),
        ContrastPair(.inspectorTabIcon, on: .inspectorBG, in: .inspector, minimum: Contrast.aaLargeText),
        ContrastPair(.inspectorTabIconActive, on: .treeSelectionBG, in: .inspector, minimum: Contrast.aaLargeText),
        // The bubble of the user lies in the panel on the right, not on the page.
        ContrastPair(.agentUserFG, on: .agentUserBG, in: .inspector),
        ContrastPair(.statusBarFG, on: .statusBarBG, in: .statusBar),
        ContrastPair(.statusBarIcon, on: .statusBarBG, in: .statusBar, minimum: Contrast.aaLargeText),
        ContrastPair(.diffAddedFG, on: .diffAddedBG), ContrastPair(.diffRemovedFG, on: .diffRemovedBG),
    ]

    /// The pairs of the tokens of schema 2. Apart from `standard`: a theme that sets none of them has nothing to check
    /// here (``ResolvedTokens/importReport()``).
    public static let schema2: [ContrastPair] = [
        ContrastPair(.prominentFG, on: .prominentBG), ContrastPair(.overdueFG, on: .overdueBG),
        ContrastPair(.stateDanger, on: .background, minimum: Contrast.aaLargeText),
        ContrastPair(.stateDangerText, on: .background), ContrastPair(.stateSuccess, on: .background),
        ContrastPair(.stateWarning, on: .background),
        ContrastPair(.sectionFG, on: .sidebarBG, in: .sidebar),
        ContrastPair(.treeSelectionStripe, on: .treeSelectionBG, in: .sidebar, minimum: Contrast.aaLargeText),
        ContrastPair(.railIconActive, on: .tabletRailActiveBG, in: .rail, minimum: Contrast.aaLargeText),
        ContrastPair(.inspectorTabIconActive, on: .inspectorTabActiveBG, in: .inspector, minimum: Contrast.aaLargeText),
        ContrastPair(.editorHeading, on: .background), ContrastPair(.text, on: .tableHeadBG),
        // As quiet as the marker of the list beside it.
        ContrastPair(.checkboxBorder, on: .background, minimum: 2.4),
        ContrastPair(.checkboxDone, on: .background, minimum: Contrast.aaLargeText),
        ContrastPair(.calendarTodayFG, on: .calendarTodayBG),
        ContrastPair(.text, on: .calendarEntryBG), ContrastPair(.text, on: .kanbanLaneBG),
        ContrastPair(.textMuted, on: .kanbanLaneBG), ContrastPair(.text, on: .cardBG),
        ContrastPair(.textMuted, on: .cardBG), ContrastPair(.text, on: .controlBG),
        ContrastPair(.text, on: .controlSelectedBG, over: .controlBG), ContrastPair(.text, on: .fieldBG),
        ContrastPair(.text, on: .dialogBG), ContrastPair(.textMuted, on: .dialogBG),
        ContrastPair(.sidebarFG, on: .menuWindowBG), ContrastPair(.text, on: .menuWindowBox, over: .menuWindowBG),
        ContrastPair(.bottomBarIcon, on: .bottomBarBG),
        ContrastPair(.bottomBarIconActive, on: .bottomBarActiveBG, over: .bottomBarBG),
    ]

    private static let base: [ContrastPair] =
        [
            ContrastPair(.text, on: .background), ContrastPair(.text, on: .chrome),
            ContrastPair(.text, on: .selection), ContrastPair(.textMuted, on: .background),
            ContrastPair(.textMuted, on: .chrome), ContrastPair(.heading, on: .background),
            ContrastPair(.accent, on: .background), ContrastPair(.tagFG, on: .tagBG),
            ContrastPair(.dateFG, on: .dateBG), ContrastPair(.badgeFG, on: .badgeBG),
            ContrastPair(.highlightFG, on: .highlightBG), ContrastPair(.syntaxCode, on: .codeBG),
            ContrastPair(.syntaxCodeLanguage, on: .codeBG), ContrastPair(.cursor, on: .background, minimum: 3),
            ContrastPair(.quoteBar, on: .background, minimum: 3),
        ]
        + [
            ColorToken.syntaxEmphasis, .syntaxStrong, .syntaxLink, .syntaxLinkTarget, .syntaxQuote, .syntaxCallout,
            .syntaxMath, .syntaxComment, .syntaxFrontmatter, .syntaxFrontmatterKey, .syntaxPriority, .syntaxBlockId,
            .syntaxKeyword, .syntaxOperator, .syntaxString, .syntaxNumber,
        ].map { ContrastPair($0, on: .background) }
        // Markdown markers and the text of finished tasks are deliberately quiet (the design mutes them, docs/09):
        // they only have to stay visible, the text around them carries the meaning.
        + [
            ContrastPair(.syntaxMarker, on: .background, minimum: 2.4),
            ContrastPair(.syntaxStrikethrough, on: .background, minimum: 3),
            ContrastPair(.gutterFG, on: .background, minimum: 2.4),
            ContrastPair(.gutterCurrent, on: .background, minimum: 3),
        ]
}

/// The measured contrast of a `ContrastPair`.
public struct ContrastResult: Sendable, Equatable {
    public var pair: ContrastPair
    public var ratio: Double
    /// Whether `ratio` reaches `pair.minimum`.
    public var passes: Bool { ratio >= pair.minimum }
}

extension ResolvedTokens {
    /// The background of a pair as it is drawn, opaque: the token composed over the composed background of the part
    /// it lies in (the token of the part itself when that is the background), over the page for a page pair. In a
    /// part with a gradient it is the one of its ``effectiveBackgrounds(of:)`` where the pair reads worst.
    public func effectiveBackground(of pair: ContrastPair) -> RGBA {
        let all = effectiveBackgrounds(of: pair)
        return all.min { ratio(of: pair, on: $0) < ratio(of: pair, on: $1) } ?? self[.background]
    }

    /// Every background the pair can be drawn on: one, or three along a gradient.
    public func effectiveBackgrounds(of pair: ContrastPair) -> [RGBA] {
        guard let area = pair.area else {
            let page = self[.background].withAlpha(1)
            let under = pair.under.map { self[$0].composited(over: page) } ?? page
            return [self[pair.background].composited(over: under)]
        }
        if pair.background == area.backgroundToken { return backgrounds(of: area) }
        return backgrounds(of: area).map { self[pair.background].composited(over: $0) }
    }

    private func ratio(of pair: ContrastPair, on background: RGBA) -> Double {
        Contrast.ratio(foreground: self[pair.foreground], background: background, over: background)
    }

    /// The contrast of a pair on its effective background (see ``effectiveBackground(of:)``).
    public func contrast(of pair: ContrastPair) -> ContrastResult {
        ContrastResult(pair: pair, ratio: ratio(of: pair, on: effectiveBackground(of: pair)))
    }

    /// The report the import of a theme warns by: the standard pairs, and the ones of schema 2 with a token the theme
    /// sets.
    public func importReport() -> [ContrastResult] {
        contrastReport(
            ContrastPair.standard
                + ContrastPair.schema2.filter { pair in
                    [pair.foreground, pair.background, pair.under].contains { $0.map(sets) ?? false }
                })
    }

    /// The color of the bars and the sidebar: `chrome`, with the accent mixed in when the option of the theme is on.
    public func chrome(tinted: OptionValue?, amount: OptionValue?) -> RGBA {
        guard case .bool(true)? = tinted, case .number(let amount)? = amount else { return self[.chrome] }
        return self[.accent].withAlpha(min(max(amount, 0), 1)).composited(over: self[.chrome])
    }

    /// The contrast of every pair of `pairs` (default `ContrastPair.standard`), in the order of `pairs`.
    public func contrastReport(_ pairs: [ContrastPair] = ContrastPair.standard) -> [ContrastResult] {
        pairs.map { contrast(of: $0) }
    }
}
