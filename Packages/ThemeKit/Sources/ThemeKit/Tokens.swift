import Foundation

/// A light or dark look of a theme.
public enum Appearance: String, Sendable, CaseIterable, Hashable, Codable {
    case light
    case dark
}

/// The color tokens of a theme. The raw value is the path of the token in `theme.json` (`tag.fg` is
/// `"tag": { "fg": … }`). The declaration order is the stable order of every output (CSS, reports).
///
/// The `syntax*` tokens are named after the token kinds of `MarkdownKit` (`TokenKind`) that the editor colors with
/// them:
///
/// | Token | `TokenKind` |
/// | --- | --- |
/// | `syntax.marker` | `syntaxMarker`, `headingMarker`, `quoteMarker`, `calloutMarker`, `listMarker`, `codeFence`, `tableSeparator`, `tableDelimiter`, `thematicBreak`, `toc`, `taskCheckbox` |
/// | `syntax.emphasis`, `syntax.strong`, `syntax.strikethrough` | `emphasis`, `strong`, `strikethrough` |
/// | `syntax.code` | `inlineCode`, `codeBlock`, `indentedCode` |
/// | `syntax.codeLanguage` | `codeLanguage` |
/// | `syntax.link` | `link`, `wikilink`, `embed`, `image`, `linkText`, `url`, `linkReference`, `imageReference`, `footnoteReference`, `linkDefinition` |
/// | `syntax.linkTarget` | `linkTarget` |
/// | `syntax.quote`, `syntax.callout` | `quote`, `callout` |
/// | `syntax.math` | `math`, `mathBlock` |
/// | `syntax.comment` | `comment` |
/// | `syntax.frontmatter`, `syntax.frontmatterKey` | `frontmatter`, `frontmatterKey` (`frontmatterDelimiter` uses `marker`) |
/// | `syntax.priority` | `priority` |
/// | `syntax.blockId` | `blockID` |
/// | `syntax.keyword`, `syntax.operator`, `syntax.string`, `syntax.number` | the source of diagrams (Mermaid, PlantUML, Graphviz): keywords and directives, arrows and edges, texts and labels, numbers (comments use `syntax.comment`) |
/// | `heading` | `heading` |
/// | `gutter.fg`, `gutter.current` | the line numbers of the editor (the current line has `gutter.current`) |
/// | `tag.*`, `date.*`, `badge.*`, `highlight.*` | the chips `tag`, `date`, `badge`/`badgeAttributes`, `highlight` |
public enum ColorToken: String, Sendable, CaseIterable, Hashable {
    case accent
    case background
    case chrome
    case text
    case textMuted
    case heading
    case border
    case selection
    case cursor
    case tagFG = "tag.fg"
    case tagBG = "tag.bg"
    case dateFG = "date.fg"
    case dateBG = "date.bg"
    case badgeFG = "badge.fg"
    case badgeBG = "badge.bg"
    case highlightFG = "highlight.fg"
    case highlightBG = "highlight.bg"
    case codeBG = "code.bg"
    case quoteBar = "quote.bar"
    case gutterFG = "gutter.fg"
    case gutterCurrent = "gutter.current"
    case syntaxMarker = "syntax.marker"
    case syntaxEmphasis = "syntax.emphasis"
    case syntaxStrong = "syntax.strong"
    case syntaxStrikethrough = "syntax.strikethrough"
    case syntaxCode = "syntax.code"
    case syntaxCodeLanguage = "syntax.codeLanguage"
    case syntaxLink = "syntax.link"
    case syntaxLinkTarget = "syntax.linkTarget"
    case syntaxQuote = "syntax.quote"
    case syntaxCallout = "syntax.callout"
    case syntaxMath = "syntax.math"
    case syntaxComment = "syntax.comment"
    case syntaxFrontmatter = "syntax.frontmatter"
    case syntaxFrontmatterKey = "syntax.frontmatterKey"
    case syntaxPriority = "syntax.priority"
    case syntaxBlockId = "syntax.blockId"
    case syntaxKeyword = "syntax.keyword"
    case syntaxOperator = "syntax.operator"
    case syntaxString = "syntax.string"
    case syntaxNumber = "syntax.number"
    // The optional tokens of the parts of the window (docs/14): a theme that does not set one gets the fallback
    // (`fallback(for:)`), so that it looks as it did before the token existed. They are not part of the preview.
    case railBG = "rail.bg"
    case railIcon = "rail.icon"
    case railIconActive = "rail.iconActive"
    case railActiveBG = "rail.activeBg"
    case toolbarBG = "toolbar.bg"
    case toolbarFG = "toolbar.fg"
    case sidebarBG = "sidebar.bg"
    /// The color at the bottom of the gradient of the sidebar, the rail and the top bar over them (docs/14).
    case sidebarBGEnd = "sidebar.bgEnd"
    case sidebarFG = "sidebar.fg"
    case sidebarMuted = "sidebar.muted"
    case treeFolder = "tree.folder"
    case treeFile = "tree.file"
    case treeDimFolder = "tree.dimFolder"
    case treeIcon = "tree.icon"
    case treeSelectionBG = "tree.selection.bg"
    case treeSelectionFG = "tree.selection.fg"
    case hoverBG = "hover.bg"
    case tabBarBG = "tabBar.bg"
    case tabBarFG = "tabBar.fg"
    case tabActiveBG = "tab.active.bg"
    case tabActiveFG = "tab.active.fg"
    case tabActiveIndicator = "tab.active.indicator"
    case noteBarBG = "noteBar.bg"
    case noteBarFG = "noteBar.fg"
    case noteBarIcon = "noteBar.icon"
    case inspectorBG = "inspector.bg"
    case inspectorFG = "inspector.fg"
    case inspectorTabIcon = "inspector.tabIcon"
    case inspectorTabIconActive = "inspector.tabIconActive"
    case agentUserBG = "agent.userBg"
    case agentUserFG = "agent.userFg"
    case agentComposerBG = "agent.composerBg"
    case agentComposerBorder = "agent.composerBorder"
    case statusBarBG = "statusBar.bg"
    case statusBarFG = "statusBar.fg"
    case statusBarIcon = "statusBar.icon"
    case divider
    case diffAddedBG = "diff.addedBg"
    case diffAddedFG = "diff.addedFg"
    case diffRemovedBG = "diff.removedBg"
    case diffRemovedFG = "diff.removedFg"
    // The tokens of schema 2 (`isSchema2`, docs/14, #1641), optional like the ones above.
    case prominentBG = "prominent.bg"
    case prominentFG = "prominent.fg"
    case overdueBG = "overdue.bg"
    case overdueFG = "overdue.fg"
    case stateDanger = "state.danger"
    case stateDangerText = "state.dangerText"
    case stateSuccess = "state.success"
    case stateWarning = "state.warning"
    case railBGEnd = "rail.bgEnd"
    case tabletRailActiveBG = "tabletRail.activeBg"
    case treeSelectionStripe = "tree.selection.stripe"
    case sectionFG = "section.fg"
    case inspectorBGEnd = "inspector.bgEnd"
    case inspectorTabActiveBG = "inspector.tabActiveBg"
    case editorHeading = "editor.heading"
    case tableHeadBG = "table.headBg"
    case checkboxBorder = "checkbox.border"
    case checkboxDone = "checkbox.done"
    case calendarTodayBG = "calendar.todayBg"
    case calendarTodayFG = "calendar.todayFg"
    case calendarEntryBG = "calendar.entryBg"
    case kanbanLaneBG = "kanban.laneBg"
    case cardBG = "card.bg"
    case cardBorder = "card.border"
    case controlBG = "control.bg"
    case controlSelectedBG = "control.selectedBg"
    case fieldBG = "field.bg"
    case fieldBorder = "field.border"
    case dialogBG = "dialog.bg"
    case menuWindowBG = "menuWindow.bg"
    case menuWindowBox = "menuWindow.box"
    case bottomBarBG = "bottomBar.bg"
    case bottomBarIcon = "bottomBar.icon"
    case bottomBarIconActive = "bottomBar.iconActive"
    case bottomBarActiveBG = "bottomBar.activeBg"

    /// The path of the only boolean token (`highlight.bold`: whether highlighted text is bold).
    static let highlightBoldPath = "highlight.bold"

    /// Tokens that are gone: a theme that still sets one loads, the value is ignored. `statusBar.border` (#944): the
    /// line over the status bar is the `divider` of the window like every other divider.
    static let retiredPaths: Set<String> = ["statusBar.border"]

    /// The names of the token groups (`tag`, `syntax`, `tree.selection`, …): every proper prefix of a path.
    static let groups: Set<String> = groups(of: allCases)

    /// The groups a theme of schema 1 may name.
    static let schema1Groups: Set<String> = groups(of: allCases.filter { !$0.isSchema2 })

    private static func groups(of tokens: [ColorToken]) -> Set<String> {
        Set(
            tokens.flatMap { token -> [String] in
                let parts = token.rawValue.split(separator: ".")
                return parts.indices.dropFirst().map { parts[..<$0].joined(separator: ".") }
            })
    }

    /// The tokens of the preview and the editor: the ones with a CSS variable. The tokens of the parts of the window
    /// (`isWindowPart`) are not in the CSS.
    public static let previewTokens: [ColorToken] = allCases.filter { !$0.isWindowPart }

    /// The optional tokens of the parts of the window (docs/14, "Tokeny částí okna"). A theme may leave each of
    /// them out; the value then comes from `fallback(for:)`.
    public var isWindowPart: Bool { Self.windowParts.contains(self) || isSchema2 }

    /// The tokens that need `"schemaVersion": 2`. Only the themes of the app may set them until the whole app draws
    /// them (#1654).
    public var isSchema2: Bool { Self.schema2.contains(self) }

    private static let schema2: Set<ColorToken> = [
        .prominentBG,
        .prominentFG,
        .overdueBG,
        .overdueFG,
        .stateDanger,
        .stateDangerText,
        .stateSuccess,
        .stateWarning,
        .railBGEnd,
        .tabletRailActiveBG,
        .treeSelectionStripe,
        .sectionFG,
        .inspectorBGEnd,
        .inspectorTabActiveBG,
        .editorHeading,
        .tableHeadBG,
        .checkboxBorder,
        .checkboxDone,
        .calendarTodayBG,
        .calendarTodayFG,
        .calendarEntryBG,
        .kanbanLaneBG,
        .cardBG,
        .cardBorder,
        .controlBG,
        .controlSelectedBG,
        .fieldBG,
        .fieldBorder,
        .dialogBG,
        .menuWindowBG,
        .menuWindowBox,
        .bottomBarBG,
        .bottomBarIcon,
        .bottomBarIconActive,
        .bottomBarActiveBG,
    ]

    private static let windowParts: Set<ColorToken> = [
        .railBG,
        .railIcon,
        .railIconActive,
        .railActiveBG,
        .toolbarBG,
        .toolbarFG,
        .sidebarBG,
        .sidebarBGEnd,
        .sidebarFG,
        .sidebarMuted,
        .treeFolder,
        .treeFile,
        .treeDimFolder,
        .treeIcon,
        .treeSelectionBG,
        .treeSelectionFG,
        .hoverBG,
        .tabBarBG,
        .tabBarFG,
        .tabActiveBG,
        .tabActiveFG,
        .tabActiveIndicator,
        .noteBarBG,
        .noteBarFG,
        .noteBarIcon,
        .inspectorBG,
        .inspectorFG,
        .inspectorTabIcon,
        .inspectorTabIconActive,
        .agentUserBG,
        .agentUserFG,
        .agentComposerBG,
        .agentComposerBorder,
        .statusBarBG,
        .statusBarFG,
        .statusBarIcon,
        .divider,
        .diffAddedBG,
        .diffAddedFG,
        .diffRemovedBG,
        .diffRemovedFG,
    ]

    /// What a window token is when the theme does not set it: an expression over other tokens (so a custom `chrome`
    /// or `text` of a user theme shows through) that gives the look the window had before the token existed.
    /// `nil` for the tokens that every theme defines.
    func fallback(for appearance: Appearance) -> TokenExpression? {  // swiftlint:disable:this cyclomatic_complexity
        let dark = appearance == .dark
        func literal(_ light: UInt32, _ darkValue: UInt32) -> TokenExpression {
            let value = dark ? darkValue : light
            return .color(
                RGBA(
                    red: Double((value >> 16) & 0xFF) / 255, green: Double((value >> 8) & 0xFF) / 255,
                    blue: Double(value & 0xFF) / 255, alpha: 1))
        }
        switch self {
        case .railBG, .sidebarBG, .tabBarBG, .statusBarBG: return .reference(.chrome)
        // The top bar over the rail and the sidebar: without a color of its own it is the sidebar, as it always was.
        case .toolbarBG: return .reference(.sidebarBG)
        // Without an end color there is no gradient: both ends are the color of the sidebar.
        case .sidebarBGEnd: return .reference(.sidebarBG)
        case .toolbarFG: return .reference(.sidebarMuted)
        case .railIcon: return .reference(.textMuted)
        case .railIconActive, .inspectorTabIconActive: return .reference(.treeSelectionFG)
        case .railActiveBG: return .reference(.treeSelectionBG)
        case .sidebarFG, .inspectorFG: return .reference(.text)
        case .sidebarMuted, .tabBarFG, .noteBarFG, .noteBarIcon, .inspectorTabIcon: return .reference(.textMuted)
        case .treeFolder, .treeFile: return .reference(.sidebarFG)
        case .treeDimFolder: return .alpha(.reference(.treeFolder), alpha: 0.55)
        case .treeIcon: return .reference(.sidebarMuted)
        case .treeSelectionBG: return .reference(.dateBG)
        case .treeSelectionFG: return .reference(.dateFG)
        case .hoverBG: return .alpha(.reference(.text), alpha: 0.06)
        case .tabActiveBG, .noteBarBG, .agentComposerBG, .agentUserFG: return .reference(.background)
        case .tabActiveFG, .agentUserBG: return .reference(.text)
        case .tabActiveIndicator: return .color(RGBA(red: 0, green: 0, blue: 0, alpha: 0))
        // The panel on the right is the chrome at half strength over the background (the half is painted over
        // `background` by the view).
        case .inspectorBG: return .alpha(.reference(.chrome), alpha: 0.5)
        case .agentComposerBorder, .divider: return .reference(.border)
        case .statusBarFG: return .reference(.textMuted)
        case .statusBarIcon: return .reference(.statusBarFG)
        case .diffAddedBG: return literal(0xE9F7EE, 0x1B3A28)
        case .diffAddedFG: return literal(0x1E6B3A, 0x7DD99E)
        case .diffRemovedBG: return literal(0xFDECEC, 0x452323)
        case .diffRemovedFG: return literal(0x9B1C1C, 0xFFA1A1)
        default: return isSchema2 ? schema2Fallback(literal: literal) : nil
        }
    }

    // swiftlint:disable cyclomatic_complexity
    /// The fallbacks of the tokens of schema 2: the color the app draws in that place without them.
    private func schema2Fallback(
        literal: (UInt32, UInt32) -> TokenExpression
    ) -> TokenExpression? {
        switch self {
        case .prominentBG, .checkboxDone, .treeSelectionStripe, .calendarTodayBG: return .reference(.accent)
        case .prominentFG: return .label(on: .prominentBG)
        case .calendarTodayFG: return .label(on: .calendarTodayBG)
        case .overdueBG: return literal(0xFFB4A8, 0xFFB4A8)
        case .overdueFG: return literal(0x8A1F14, 0x8A1F14)
        case .stateDanger: return literal(0xD94A38, 0xF06A5C)
        case .stateDangerText: return literal(0xB2382A, 0xFF8A7A)
        // "Done" has always been the green of the diff.
        case .stateSuccess: return .reference(.diffAddedFG)
        case .stateWarning: return literal(0x8A5200, 0xF6C57E)
        // Without an end color there is no gradient (a rail in the gradient of the sidebar: `TokenResolver`).
        case .railBGEnd: return .reference(.railBG)
        case .inspectorBGEnd: return .reference(.inspectorBG)
        case .tabletRailActiveBG, .bottomBarActiveBG: return .color(RGBA(red: 0, green: 0, blue: 0, alpha: 0))
        case .sectionFG: return .reference(.sidebarMuted)
        case .inspectorTabActiveBG: return .reference(.treeSelectionBG)
        case .editorHeading: return .reference(.text)
        case .tableHeadBG, .kanbanLaneBG, .bottomBarBG: return .reference(.chrome)
        case .checkboxBorder: return .reference(.syntaxMarker)
        case .calendarEntryBG: return .alpha(.reference(.text), alpha: 0.06)
        case .cardBG, .controlSelectedBG, .dialogBG: return .reference(.background)
        case .cardBorder, .fieldBorder: return .reference(.border)
        case .controlBG, .fieldBG: return .alpha(.reference(.text), alpha: 0.08)
        case .menuWindowBG: return .reference(.sidebarBG)
        case .menuWindowBox: return .menuWindowBox
        case .bottomBarIcon: return .reference(.textMuted)
        case .bottomBarIconActive: return .reference(.dateFG)
        default: return nil
        }
    }
    // swiftlint:enable cyclomatic_complexity

    /// The color a token has in `appearance` when no theme sets it, for the tokens whose fallback is a fixed color.
    public func fixedColor(for appearance: Appearance) -> RGBA? {
        guard case .color(let color)? = fallback(for: appearance) else { return nil }
        return color
    }

    /// The name of the CSS custom property: `--n62-` and the path in kebab case (`--n62-syntax-link-target`).
    public var cssName: String { "--n62-" + ColorToken.kebab(rawValue) }

    static func kebab(_ name: String) -> String {
        var result = ""
        for character in name {
            if character == "." {
                result.append("-")
            } else if character.isUppercase {
                result.append("-")
                result.append(contentsOf: character.lowercased())
            } else {
                result.append(character)
            }
        }
        return result
    }
}

/// How a token is defined in `theme.json`.
indirect enum TokenExpression: Sendable, Equatable {
    /// A literal `#RRGGBB`.
    case color(RGBA)
    /// A reference to another token of the same appearance (`"accent"`).
    case reference(ColorToken)
    /// `{ "mix": [a, b, amount] }`: a mixed with b in OKLCH.
    case mix(TokenExpression, TokenExpression, amount: Double)
    /// `{ "alpha": [a, alpha] }`: a with its alpha replaced.
    case alpha(TokenExpression, alpha: Double)
    /// White where it reads on the token, else black. Only in fallbacks, it cannot be written in a theme.
    case label(on: ColorToken)
    /// The boxes of the menu bar window: the sidebar brought close to the page. Only in fallbacks.
    case menuWindowBox
}

/// The tokens of one appearance as written (or after being merged with the defaults).
struct TokenSet: Sendable, Equatable {
    var colors: [ColorToken: TokenExpression] = [:]
    var highlightBold: Bool?
}
