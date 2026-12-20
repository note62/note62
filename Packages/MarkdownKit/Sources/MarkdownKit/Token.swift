import Foundation

/// State of a task checkbox (`[ ]`, `[@]`, `[x]`, `[-]`, `[~]`), see docs/07.
public enum TaskMarkerState: Sendable, Hashable {
    case open
    case inProgress
    case done
    case cancelled
    case postponed
}

/// What a `Token` is. Block tokens that say "line" cover the whole line from the start of its content (after
/// the markers of the enclosing quotes and list items) up to and including the line terminator, so an editor
/// can paint a continuous background. All other tokens cover exactly the characters of the element.
public enum TokenKind: Sendable, Hashable {
    // Frontmatter
    /// A frontmatter line, including the `---` lines (line).
    case frontmatter
    /// The `---` (or `...`) line that opens or closes the frontmatter.
    case frontmatterDelimiter
    /// A `key:` at the start of a frontmatter line (the key and the colon).
    case frontmatterKey

    // Blocks
    /// An ATX heading line with its level 1...6 (line).
    case heading(level: Int)
    /// The `#` characters of a heading.
    case headingMarker
    /// A line of a fenced code block, including both fence lines (line).
    case codeBlock
    /// The run of backticks or tildes of an opening or closing fence.
    case codeFence
    /// The first word of the info string of an opening fence (the language).
    case codeLanguage
    /// A line of an indented code block (line).
    case indentedCode
    /// A line of a blockquote (line). Callouts use `callout` instead.
    case quote
    /// A line of a callout, a blockquote that starts with `[!type]` (line).
    case callout
    /// A `>` character.
    case quoteMarker
    /// The `[!type]` with an optional `+` or `-` at the start of a callout.
    case calloutMarker
    /// A bullet (`-`, `*`, `+`) or a number with a dot (`1.`).
    case listMarker
    /// The `[ ]`, `[@]`, `[x]` or `[-]` of a task.
    case taskCheckbox(TaskMarkerState)
    /// The rest of a task line after its checkbox.
    case taskText(TaskMarkerState)
    /// The header row of a table (line).
    case tableHeader
    /// The `| --- | --- |` row of a table (line).
    case tableDelimiter
    /// A body row of a table (line).
    case tableRow
    /// An unescaped `|` between cells of a table row.
    case tableSeparator
    /// A line of a display math block, `$$` on its own lines or `$$ x $$` on one line, including the `$$` lines
    /// (line). The block ends with the line that has a `$$` or with its container.
    case mathBlock
    /// A thematic break (`---`, `***`, `___`) (line).
    case thematicBreak
    /// `${toc}` alone on a line.
    case toc
    /// A `%% comment %%`, possibly continuing over several lines (one token per line).
    case comment

    // Inline
    /// A character that only marks syntax: emphasis delimiters, backticks, `[[` and `]]`.
    case syntaxMarker
    case emphasis
    case strong
    case strikethrough
    case highlight
    case inlineCode
    /// `[[Note]]`, `[[Note#Heading|text]]` including the brackets.
    case wikilink
    /// `![[file.png]]` including the brackets.
    case embed
    /// A Markdown link `[text](url)`.
    case link
    /// A Markdown image `![alt](url)`.
    case image
    /// A reference link `[text][label]`, `[label][]` or `[label]` whose label is defined in the note (a link
    /// without a destination of its own: `MarkdownDocument.links` has the link of its definition, see `Link`).
    case linkReference
    /// A reference image `![alt][label]`, `![label][]` or `![label]` whose label is defined in the note.
    case imageReference
    /// A reference to a footnote `[^name]` whose note is defined (`[^name]: text`).
    case footnoteReference
    /// The `[label]:` of a link reference definition (`[label]: /url "title"`) or of a footnote
    /// (`[^name]: text`); the destination of a link definition is a `linkTarget`.
    case linkDefinition
    /// The label of a Markdown link or image, or the text after `|` in a wikilink.
    case linkText
    /// The target: the destination of a Markdown link or the part of a wikilink before `|`.
    case linkTarget
    /// A bare URL or an `<autolink>`.
    case url
    /// Inline math `$x^2$`.
    case math
    case tag
    /// `@2026-12-11` with an optional ` 09:30`.
    case date
    /// A standalone `!`, `!!` or `!!!` in a task, with the number of exclamation marks.
    case priority(level: Int)
    /// `[text]{.badge .green}`.
    case badge
    /// The `{.badge .green}` part of a badge.
    case badgeAttributes
    /// A `^id` at the end of a block.
    case blockID
    /// A raw inline HTML tag (`<span title="x">`, `</span>`) or comment (`<!-- x -->`) inside a line: markup, not
    /// text of the line (the text between two tags is text).
    case inlineHTML
}

/// A classified range of the text. Offsets count UTF-16 code units (what `NSString` and TextKit use) from the
/// start of the whole text. Tokens may nest (`strong` contains `syntaxMarker`s, `quote` contains everything
/// else on its line); they come ordered by start, outer before inner.
public struct Token: Sendable, Hashable {
    public var kind: TokenKind
    public var range: Range<Int>

    public init(kind: TokenKind, range: Range<Int>) {
        self.kind = kind
        self.range = range
    }

    /// The range as `NSRange`, for TextKit.
    public var nsRange: NSRange { NSRange(location: range.lowerBound, length: range.count) }
}
