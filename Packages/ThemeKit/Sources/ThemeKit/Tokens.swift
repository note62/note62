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

    /// The path of the only boolean token (`highlight.bold`: whether highlighted text is bold).
    static let highlightBoldPath = "highlight.bold"

    /// The names of the token groups (`tag`, `syntax`, …).
    static let groups: Set<String> = Set(
        allCases.compactMap { token in
            let parts = token.rawValue.split(separator: ".")
            return parts.count == 2 ? String(parts[0]) : nil
        })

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
}

/// The tokens of one appearance as written (or after being merged with the defaults).
struct TokenSet: Sendable, Equatable {
    var colors: [ColorToken: TokenExpression] = [:]
    var highlightBold: Bool?
}
