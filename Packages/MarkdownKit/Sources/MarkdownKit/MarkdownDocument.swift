import Foundation

/// The lines of a text: where each starts and where its content ends (before the terminator).
struct LineIndex: Sendable, Hashable {
    var starts: [Int] = []
    var contentEnds: [Int] = []
    var length = 0

    var count: Int { starts.count }

    func end(of line: Int) -> Int { line + 1 < starts.count ? starts[line + 1] : length }

    /// The line that contains the UTF-16 offset (the last line for the end of the text, 0 for an empty text).
    func line(at offset: Int) -> Int {
        guard !starts.isEmpty else { return 0 }
        let position = min(max(offset, 0), length)
        var low = 0
        var high = starts.count - 1
        while low < high {
            let mid = (low + high + 1) / 2
            if starts[mid] <= position { low = mid } else { high = mid - 1 }
        }
        return low
    }

    func location(_ range: Range<Int>) -> SourceSpan {
        let first = line(at: range.lowerBound)
        let last = range.isEmpty ? first : max(first, line(at: range.upperBound - 1))
        let column = starts.isEmpty ? range.lowerBound : range.lowerBound - starts[first]
        return SourceSpan(range: range, lines: first...last, column: column)
    }
}

/// The semantic model of a note (docs/02): frontmatter, headings, links, tags, block IDs, callouts, comments,
/// code blocks and the lines of tasks, each with its position.
///
/// It is built on `MarkdownTokenizer`, so the block structure (quotes, lists, fenced code, `%%` comments,
/// frontmatter) is the one the editor highlights and `TasksKit` uses: what the tokenizer marks as a link or a tag
/// is a link or a tag here, and nothing in code or in a comment is. Where it differs from CommonMark is listed at
/// `MarkdownTokenizer`. An element that is not closed (`%%`, a frontmatter, `[[`) is plain text and is not in the
/// model; a fenced code block that is not closed is in it (`isClosed == false`).
///
/// ```swift
/// let note = MarkdownDocument(text)
/// for link in note.links where link.kind == .wikilink { index.add(link.noteReference, link.heading) }
/// let title = note.frontmatter?.title ?? note.headings.first?.text
/// ```
///
/// Positions are UTF-16 offsets and 0-based lines (see `SourceSpan`). The model is a value: build a new one
/// after each change of the text. Parsing is linear in the size of the text.
public struct MarkdownDocument: Sendable {
    /// The text the model was built from.
    public let text: String
    /// All tokens of the text, as `MarkdownTokenizer` reports them.
    public let tokens: [Token]
    /// The frontmatter, nil when the note has none (a frontmatter that is not closed is not one).
    public let frontmatter: Frontmatter?
    public let headings: [Heading]
    /// Wikilinks, embeds, Markdown links and images, in the order of the text, and the definitions of reference
    /// links (`[label]: destination`, one for each label, see `Link`; the uses `[text][label]` are not listed). Links
    /// in code and in comments are not there. Bare URLs and `<autolinks>` are not links of the vault and not listed.
    public let links: [Link]
    public let tags: [Tag]
    public let blockIDs: [BlockID]
    public let callouts: [Callout]
    public let comments: [HiddenComment]
    /// Fenced code blocks (also those in quotes and list items), indented code is not listed.
    public let codeBlocks: [CodeBlock]
    /// Display math blocks `$$ ... $$` (inline `$x$` is a `math` token only).
    public let mathBlocks: [MathBlock]
    /// The lines of tasks (not in code or in comments). Parsing them is `TasksKit`'s job.
    public let taskLines: [TaskLine]

    private let units: [UInt16]
    private let index: LineIndex

    /// Parses `text`. Never fails: whatever is not valid is plain text (an invalid frontmatter keeps its
    /// `error`).
    public init(_ text: String) {
        let tokenizer = MarkdownTokenizer(text)
        var builder = DocumentBuilder(tokenizer: tokenizer)
        builder.build()
        self.text = text
        tokens = builder.tokens
        units = builder.units
        index = builder.index
        frontmatter = builder.frontmatter
        headings = builder.headings
        links = builder.links
        tags = builder.tags
        blockIDs = builder.blockIDs
        callouts = builder.callouts
        comments = builder.comments
        codeBlocks = builder.codeBlocks
        mathBlocks = builder.mathBlocks
        taskLines = builder.taskLines
    }

    // MARK: Lines and positions

    /// The number of lines. A final line terminator does not start another line; an empty text has none.
    public var lineCount: Int { index.count }

    /// Length of the text in UTF-16 code units.
    public var utf16Count: Int { index.length }

    /// The line that contains a UTF-16 offset (the last line for the end of the text).
    public func line(at offset: Int) -> Int { index.line(at: offset) }

    /// The range of a line with its terminator. An empty range for a line out of bounds.
    public func lineRange(_ line: Int) -> Range<Int> {
        guard line >= 0, line < index.count else { return index.length..<index.length }
        return index.starts[line]..<index.end(of: line)
    }

    /// The range of a line without its terminator.
    public func lineContentRange(_ line: Int) -> Range<Int> {
        guard line >= 0, line < index.count else { return index.length..<index.length }
        return index.starts[line]..<index.contentEnds[line]
    }

    /// The text of a line without its terminator.
    public func lineText(_ line: Int) -> String { substring(lineContentRange(line)) }

    /// The text of a range of UTF-16 offsets (clamped to the text).
    public func substring(_ range: Range<Int>) -> String {
        let lower = min(max(range.lowerBound, 0), units.count)
        let upper = min(max(range.upperBound, lower), units.count)
        return String(decoding: units[lower..<upper], as: UTF16.self)
    }

    /// The location of a range of UTF-16 offsets.
    public func location(of range: Range<Int>) -> SourceSpan { index.location(range) }
}
