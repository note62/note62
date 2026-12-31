import Foundation
import MarkdownKit

/// A color of the editor by its role. The raw value is the path of the color token in `theme.json`
/// (`ThemeKit.ColorToken`), so the AppKit / UIKit part looks the color up with it; this file stays free of
/// platform types and runs on Linux.
public enum ColorRole: String, Sendable, Hashable, CaseIterable {
    case text
    case textMuted
    case accent
    case heading
    case editorHeading = "editor.heading"
    case checkboxBorder = "checkbox.border"
    case tagFG = "tag.fg"
    case tagBG = "tag.bg"
    case dateFG = "date.fg"
    case dateBG = "date.bg"
    case badgeFG = "badge.fg"
    case badgeBG = "badge.bg"
    case highlightFG = "highlight.fg"
    case highlightBG = "highlight.bg"
    case codeBG = "code.bg"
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
}

/// Which element is drawn as a chip: the text stays in the file, only the drawing differs (docs/03).
public enum ChipKind: String, Sendable, Hashable {
    case tag
    case date
    case badge
}

/// How a piece of text looks, without fonts and colors of a platform. `TextStyle`s of nested tokens are
/// merged (`merged(with:)`), the platform turns the result into attributes.
public struct TextStyle: Sendable, Hashable {
    public var foreground: ColorRole?
    public var background: ColorRole?
    public var bold = false
    public var italic = false
    public var strikethrough = false
    /// Font size relative to the editor font; headings.
    public var sizeScale: Double?
    public var chip: ChipKind?
    /// The font of highlighted text follows `highlight.bold` of the theme.
    public var followsHighlightBold = false
    /// Text of a callout: the markers inside it (`>`) get the callout color.
    public var inCallout = false
    /// Text of a wikilink or an embed: the whole link, brackets and target, has the link color (as in the design).
    public var inWikilink = false

    public init() {}

    /// This style with `inner` on top: colors, size, chip and task of the inner one win, the flags add up.
    public func merged(with inner: TextStyle) -> TextStyle {
        var result = self
        result.foreground = inner.foreground ?? foreground
        result.background = inner.background ?? background
        result.bold = bold || inner.bold
        result.italic = italic || inner.italic
        result.strikethrough = strikethrough || inner.strikethrough
        result.sizeScale = inner.sizeScale ?? sizeScale
        result.chip = inner.chip ?? chip
        result.followsHighlightBold = followsHighlightBold || inner.followsHighlightBold
        result.inCallout = inCallout || inner.inCallout
        result.inWikilink = inWikilink || inner.inWikilink
        if inCallout, inner.foreground == .syntaxMarker || inner.foreground == .checkboxBorder {
            result.foreground = .syntaxCallout
        }
        if inWikilink, inner.foreground == .syntaxMarker || inner.foreground == .syntaxLinkTarget {
            result.foreground = .syntaxLink
        }
        return result
    }

    private init(
        foreground: ColorRole? = nil, background: ColorRole? = nil, bold: Bool = false, italic: Bool = false,
        strikethrough: Bool = false, sizeScale: Double? = nil, chip: ChipKind? = nil, inCallout: Bool = false,
        inWikilink: Bool = false
    ) {
        self.inCallout = inCallout
        self.inWikilink = inWikilink
        self.foreground = foreground
        self.background = background
        self.bold = bold
        self.italic = italic
        self.strikethrough = strikethrough
        self.sizeScale = sizeScale
        self.chip = chip
    }

    // swiftlint:disable cyclomatic_complexity
    /// The style of a token kind, from the table in docs/03.
    public static func style(for kind: TokenKind) -> TextStyle {
        switch kind {
        case .frontmatter: TextStyle(foreground: .syntaxFrontmatter)
        case .frontmatterDelimiter: TextStyle(foreground: .syntaxFrontmatter)
        case .frontmatterKey: TextStyle(foreground: .syntaxFrontmatterKey)
        case .heading(let level): TextStyle(foreground: .editorHeading, bold: true, sizeScale: headingScale(level))
        case .headingMarker: TextStyle(foreground: .syntaxMarker)
        case .codeBlock, .indentedCode: TextStyle(foreground: .syntaxCode)
        case .codeFence: TextStyle(foreground: .syntaxMarker)
        case .codeLanguage: TextStyle(foreground: .syntaxCodeLanguage)
        case .quote: TextStyle(foreground: .syntaxQuote)
        case .callout: TextStyle(inCallout: true)
        case .quoteMarker: TextStyle(foreground: .syntaxMarker)
        case .calloutMarker: TextStyle(foreground: .syntaxCallout, bold: true)
        case .listMarker: TextStyle(foreground: .syntaxMarker)
        // The checkbox stays visible text (docs/03): `[ ]` and `[~]` quiet like the other syntax, `[@]` accent and bold, `[x]` and
        // `[-]` grey and struck through. Clickable circles are only in the preview.
        case .taskCheckbox(let state):
            switch state {
            case .open, .postponed: TextStyle(foreground: .checkboxBorder)
            case .inProgress: TextStyle(foreground: .accent, bold: true)
            case .done, .cancelled: TextStyle(foreground: .syntaxStrikethrough, strikethrough: true)
            }
        case .taskText(let state):
            switch state {
            case .open, .inProgress, .postponed: TextStyle()
            case .done: TextStyle(foreground: .syntaxStrikethrough, strikethrough: true)
            case .cancelled: TextStyle(foreground: .syntaxStrikethrough, strikethrough: true)
            }
        case .tableHeader: TextStyle(bold: true)
        case .tableDelimiter, .tableSeparator, .thematicBreak, .toc: TextStyle(foreground: .syntaxMarker)
        case .tableRow: TextStyle()
        case .comment: TextStyle(foreground: .syntaxComment, italic: true)
        case .syntaxMarker: TextStyle(foreground: .syntaxMarker)
        case .emphasis: TextStyle(foreground: .syntaxEmphasis, italic: true)
        case .strong: TextStyle(foreground: .syntaxStrong, bold: true)
        case .strikethrough: TextStyle(foreground: .syntaxStrikethrough, strikethrough: true)
        case .highlight:
            {
                var style = TextStyle(foreground: .highlightFG, background: .highlightBG)
                style.followsHighlightBold = true
                return style
            }()
        case .inlineCode: TextStyle(foreground: .syntaxCode, background: .codeBG)
        case .wikilink, .embed: TextStyle(foreground: .syntaxLink, inWikilink: true)
        case .link, .image, .linkText, .url, .linkReference, .imageReference, .footnoteReference, .linkDefinition:
            TextStyle(foreground: .syntaxLink)
        case .linkTarget: TextStyle(foreground: .syntaxLinkTarget)
        case .math, .mathBlock: TextStyle(foreground: .syntaxMath)
        case .tag: TextStyle(foreground: .tagFG, chip: .tag)
        case .date: TextStyle(foreground: .dateFG, chip: .date)
        case .priority: TextStyle(foreground: .syntaxPriority, bold: true)
        case .badge: TextStyle(foreground: .badgeFG, chip: .badge)
        case .badgeAttributes: TextStyle(foreground: .syntaxMarker)
        case .blockID: TextStyle(foreground: .syntaxBlockId)
        // looks as it did before it had a token: plain text
        case .inlineHTML: TextStyle()
        }
    }
    // swiftlint:enable cyclomatic_complexity

    /// The style of a token of a diagram source (docs/03).
    public static func style(for kind: DiagramTokenKind) -> TextStyle {
        switch kind {
        case .keyword: TextStyle(foreground: .syntaxKeyword, bold: true)
        case .operator: TextStyle(foreground: .syntaxOperator)
        case .string: TextStyle(foreground: .syntaxString)
        case .number: TextStyle(foreground: .syntaxNumber)
        case .comment: TextStyle(foreground: .syntaxComment, italic: true)
        }
    }

    /// Heading sizes of docs/03: H1 1.3x, H2 1.11x (15 pt next to 13.5 pt text in the design), H3 1.05x.
    static func headingScale(_ level: Int) -> Double {
        switch level {
        case 1: 1.3
        case 2: 1.11
        case 3: 1.05
        default: 1.0
        }
    }
}

/// A range of the text with one style.
public struct StyleRun: Sendable, Equatable {
    public var range: Range<Int>
    public var style: TextStyle
}

/// A list item whose continuation lines are indented: they begin under the text, not under the marker.
public struct HangingIndent: Sendable, Equatable {
    /// Start of the line.
    public var lineStart: Int
    /// Where the text of the item starts (UTF-16 offset in the whole text).
    public var textStart: Int

    /// The indent in characters of a monospaced font.
    public var columns: Int { textStart - lineStart }
}

/// Turns the tokens of `MarkdownKit` into styled runs.
public enum StylePlanner {
    /// The runs inside `range`. `tokens` come ordered by start, outer before inner (as `MarkdownTokenizer`
    /// reports them); where tokens nest, the styles are merged, the inner one on top. Text that no token
    /// covers has no run (it has the base style).
    public static func runs(for tokens: [Token], in range: Range<Int>) -> [StyleRun] {
        var runs: [StyleRun] = []
        var active: [(end: Int, style: TextStyle)] = []
        var index = 0
        var position = range.lowerBound
        while position < range.upperBound {
            while index < tokens.count, tokens[index].range.lowerBound <= position {
                let token = tokens[index]
                if token.range.upperBound > position {
                    active.append((token.range.upperBound, TextStyle.style(for: token.kind)))
                }
                index += 1
            }
            active.removeAll { $0.end <= position }
            if active.isEmpty {
                guard index < tokens.count else { break }
                position = max(position, tokens[index].range.lowerBound)
                continue
            }
            var next = range.upperBound
            if index < tokens.count { next = min(next, tokens[index].range.lowerBound) }
            for item in active { next = min(next, item.end) }
            var merged = TextStyle()
            for item in active { merged = merged.merged(with: item.style) }
            if let last = runs.last, last.range.upperBound == position, last.style == merged {
                runs[runs.count - 1].range = last.range.lowerBound..<next
            } else {
                runs.append(StyleRun(range: position..<next, style: merged))
            }
            position = next
        }
        return runs
    }

    /// The list items among `tokens`, with the offset of the first character of their text. `lineStart`
    /// finds the start of the line of an offset.
    public static func hangingIndents(for tokens: [Token], lineStart: (Int) -> Int) -> [HangingIndent] {
        var result: [HangingIndent] = []
        for (offset, token) in tokens.enumerated() where token.kind == .listMarker {
            var textStart = token.range.upperBound + 1
            if offset + 1 < tokens.count, case .taskCheckbox = tokens[offset + 1].kind {
                let checkbox = tokens[offset + 1].range
                if checkbox.lowerBound == token.range.upperBound + 1 { textStart = checkbox.upperBound + 1 }
            }
            result.append(HangingIndent(lineStart: lineStart(token.range.lowerBound), textStart: textStart))
        }
        return result
    }
}
