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

    init(appearance: Appearance, colors: [ColorToken: RGBA], highlightBold: Bool) {
        self.appearance = appearance
        self.colors = colors
        self.highlightBold = highlightBold
    }

    /// The color of a token.
    public subscript(token: ColorToken) -> RGBA {
        // Complete by construction (the resolver reports a missing token as an error); the fallback is never used.
        colors[token] ?? .black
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

/// A pair of tokens whose contrast is checked: text (`foreground`) on `background`, painted over `base`.
public struct ContrastPair: Sendable, Hashable {
    public var foreground: ColorToken
    public var background: ColorToken
    /// The minimum ratio: 4.5 for text, 3 for large text and interface elements.
    public var minimum: Double
    /// What a translucent `background` is painted over: the window background by default, the background of the
    /// part of the window for a selection (the selected row lies on the sidebar, not on the page).
    public var base: ColorToken

    public init(
        _ foreground: ColorToken, on background: ColorToken, over base: ColorToken = .background,
        minimum: Double = Contrast.aaNormalText
    ) {
        self.foreground = foreground
        self.background = background
        self.base = base
        self.minimum = minimum
    }

    /// The pairs that a theme should keep readable: text on the window, sidebar and selection, the chips, code
    /// and every color of the syntax highlighting on the window background, and the text of the parts of the
    /// window (`windowParts`).
    public static let standard: [ContrastPair] = base + windowParts

    /// The text and the icons of the parts of the window on their backgrounds (icons at 3 : 1, interface elements). The ones that are quiet by design
    /// (the dimmed folders, the icons of the tree) are not here.
    public static let windowParts: [ContrastPair] = [
        ContrastPair(.sidebarFG, on: .sidebarBG), ContrastPair(.sidebarMuted, on: .sidebarBG),
        ContrastPair(.treeFolder, on: .sidebarBG), ContrastPair(.treeFile, on: .sidebarBG),
        ContrastPair(.treeSelectionFG, on: .treeSelectionBG, over: .sidebarBG),
        ContrastPair(.railIcon, on: .railBG, minimum: Contrast.aaLargeText),
        ContrastPair(.railIconActive, on: .railActiveBG, over: .railBG, minimum: Contrast.aaLargeText),
        ContrastPair(.tabBarFG, on: .tabBarBG),
        ContrastPair(.tabActiveFG, on: .tabActiveBG), ContrastPair(.noteBarFG, on: .noteBarBG),
        ContrastPair(.noteBarIcon, on: .noteBarBG, minimum: Contrast.aaLargeText),
        ContrastPair(.inspectorFG, on: .inspectorBG),
        ContrastPair(.inspectorTabIcon, on: .inspectorBG, minimum: Contrast.aaLargeText),
        ContrastPair(.inspectorTabIconActive, on: .treeSelectionBG, over: .inspectorBG, minimum: Contrast.aaLargeText),
        ContrastPair(.agentUserFG, on: .agentUserBG),
        ContrastPair(.statusBarFG, on: .statusBarBG),
        ContrastPair(.statusBarIcon, on: .statusBarBG, minimum: Contrast.aaLargeText),
        ContrastPair(.diffAddedFG, on: .diffAddedBG), ContrastPair(.diffRemovedFG, on: .diffRemovedBG),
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
    /// The contrast of a pair. A translucent background (a chip, a selection) is painted over `pair.base` (by
    /// default the `background` token; a base that is translucent itself lies on the `background`), then the
    /// foreground over that.
    public func contrast(of pair: ContrastPair) -> ContrastResult {
        let base = self[pair.base].composited(over: self[.background].withAlpha(1))
        let ratio = Contrast.ratio(foreground: self[pair.foreground], background: self[pair.background], over: base)
        return ContrastResult(pair: pair, ratio: ratio)
    }

    /// The contrast of every pair of `pairs` (default `ContrastPair.standard`), in the order of `pairs`.
    public func contrastReport(_ pairs: [ContrastPair] = ContrastPair.standard) -> [ContrastResult] {
        pairs.map { contrast(of: $0) }
    }
}
