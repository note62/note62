import Foundation
import MarkdownKit

/// What the preview shows of one source line, with where each shown character is in the source (docs/04, "Výběr a
/// vstup do editace"). The preview does not show comments (`%% … %%`), the delimiters of emphasis, the brackets and
/// the addresses of links and images, the target of a wikilink that has an alias, nor the markers of a list, a quote, a
/// heading or a task; the text of inline code it shows as written. What is syntax and what is text is decided by the
/// tokenizer of `MarkdownKit`, the same that colors the editor, so the words of the page and the words found here
/// are the same ones, and there is no rule of its own for any of the cases.
struct VisibleLine {
    /// The shown text of the line.
    let text: NSString
    /// The pieces of the source the text is made of, in order: where each starts in the source and how long it is.
    private let pieces: [(source: Int, length: Int)]

    /// The words of the page: a run of letters, numbers and `_` (`Web/src/selection.js`).
    private static let words = try? NSRegularExpression(pattern: "[\\p{L}\\p{N}_]+")

    /// What the preview shows of the text a token covers.
    enum Role: Equatable {
        /// The text as written.
        case text
        /// Nothing: syntax, or something that is not text of the page.
        case nothing
        /// Only the label of the link (`linkText`): the brackets and the address are not shown.
        case label
        /// A wikilink: its target is shown, unless it has an alias (`[[target|alias]]`), which is shown instead.
        case aliasable
        /// The destination of a link definition: not shown, unless a link around it takes care of it.
        case destination
        /// `[label]: address` is not shown at all; the `[^note]:` of a footnote is not, but its text is.
        case definition
    }

    /// What the preview shows of each kind of token. Every kind is named, so that a new one cannot pass unnoticed.
    static func role(of kind: TokenKind) -> Role {
        switch kind {
        case .frontmatter, .frontmatterDelimiter, .frontmatterKey: .nothing
        case .heading, .codeBlock, .indentedCode, .quote, .callout, .taskText: .text
        case .tableHeader, .tableRow, .tableSeparator: .text
        case .headingMarker, .codeFence, .codeLanguage, .quoteMarker, .calloutMarker, .listMarker: .nothing
        case .taskCheckbox, .tableDelimiter, .thematicBreak, .toc, .comment, .syntaxMarker: .nothing
        case .emphasis, .strong, .strikethrough, .highlight, .inlineCode: .text
        case .url, .tag, .date, .priority, .badge, .linkText: .text
        case .badgeAttributes, .blockID: .nothing
        // a formula is drawn, not written out: its source is not text of the page
        case .math, .mathBlock: .nothing
        // a picture and an embedded file or note are not text of the line, and a footnote mark shows a number
        case .image, .embed, .imageReference, .footnoteReference: .nothing
        case .link, .linkReference: .label
        case .wikilink: .aliasable
        case .linkTarget: .destination
        case .linkDefinition: .definition
        }
    }

    /// The line that starts at the offset `start` of `source`.
    init(lineAt start: Int, in source: NSString) {
        var end = NSMaxRange(source.lineRange(for: NSRange(location: start, length: 0)))
        while end > start, [10, 13].contains(source.character(at: end - 1)) { end -= 1 }
        let line = start..<end
        let hidden = Self.hiddenRanges(in: line, of: source)
        var pieces: [(source: Int, length: Int)] = []
        var shown = ""
        var at = start
        for range in hidden + [end..<end] {
            if range.lowerBound > at {
                pieces.append((at, range.lowerBound - at))
                shown += source.substring(with: NSRange(location: at, length: range.lowerBound - at))
            }
            at = max(at, range.upperBound)
        }
        self.pieces = pieces
        text = shown as NSString
    }

    /// The ranges of the line that are not shown, ordered and not overlapping.
    private static func hiddenRanges(in line: Range<Int>, of source: NSString) -> [Range<Int>] {
        guard !line.isEmpty else { return [] }
        let tokenizer = MarkdownTokenizer(source as String)
        let tokens = tokenizer.tokens(in: line)
        var hidden: [Range<Int>] = []
        func hide(_ range: Range<Int>) {
            let clipped = max(range.lowerBound, line.lowerBound)..<min(range.upperBound, line.upperBound)
            if !clipped.isEmpty { hidden.append(clipped) }
        }
        for token in tokens {
            switch role(of: token.kind) {
            case .text:
                break
            case .nothing:
                // a picture has no text of the page, and an embedded note brings content of its own that belongs to no
                // line of this one (a file or an unresolved embed shows its name, which the line cannot tell apart)
                hide(token.range)
            case .label:
                // only the label of a link is shown: everything else of it, the address too, is not
                let label = inside(token, tokens, kind: .linkText)
                hide(token.range.lowerBound..<(label?.lowerBound ?? token.range.upperBound))
                if let label { hide(label.upperBound..<token.range.upperBound) }
            case .aliasable:
                // the target is not shown when the link has an alias (`[[target|alias]]`)
                let alias = inside(token, tokens, kind: .linkText)
                if alias != nil, let target = inside(token, tokens, kind: .linkTarget) { hide(target) }
            case .destination:
                // the destination of a link is dealt with by the link; one that stands alone is a definition's
                let owned = tokens.contains { owner in
                    owner != token && owner.range.lowerBound <= token.range.lowerBound
                        && owner.range.upperBound >= token.range.upperBound
                        && [Role.label, .aliasable, .nothing].contains(role(of: owner.kind))
                }
                if !owned { hide(token.range) }
            case .definition:
                let head = NSRange(location: token.range.lowerBound, length: min(2, token.range.count))
                let isFootnote = source.substring(with: head) == "[^"
                hide(isFootnote ? token.range : token.range.lowerBound..<line.upperBound)
            }
        }
        hidden += htmlTags(in: line, of: source, tokens: tokens)
        hidden += commentRanges(in: line, source, tokenizer)
        return merged(hidden)
    }

    /// The range of the first token of `kind` that lies inside `outer`.
    private static func inside(_ outer: Token, _ tokens: [Token], kind: TokenKind) -> Range<Int>? {
        tokens.first {
            $0.kind == kind && $0.range.lowerBound >= outer.range.lowerBound
                && $0.range.upperBound <= outer.range.upperBound
        }?.range
    }

    /// The tags of raw HTML (`<span class="c">`, `</b>`): the page draws what they make, not them. Code, an address in angle
    /// brackets and a comment hold `<` as the text it is.
    private static func htmlTags(in line: Range<Int>, of source: NSString, tokens: [Token]) -> [Range<Int>] {
        guard let tag = try? NSRegularExpression(pattern: "</?[A-Za-z][^<>\\n]*>") else { return [] }
        let literal: Set<TokenKind> = [.inlineCode, .codeBlock, .indentedCode, .url, .comment]
        let inLine = NSRange(location: line.lowerBound, length: line.count)
        return tag.matches(in: source as String, range: inLine).compactMap { match in
            let range = match.range.location..<NSMaxRange(match.range)
            let inLiteral = tokens.contains { literal.contains($0.kind) && $0.range.overlaps(range) }
            return inLiteral ? nil : range
        }
    }

    /// The parts of the line that are in an HTML comment (`<!-- … -->`, which may start on an earlier line and go on
    /// over later ones): the page does not draw them. A comment in code is text as written.
    private static func commentRanges(in line: Range<Int>, _ s: NSString, _ md: MarkdownTokenizer) -> [Range<Int>] {
        guard let comment = try? NSRegularExpression(pattern: "<!--[\\s\\S]*?-->") else { return [] }
        let code: Set<TokenKind> = [.inlineCode, .codeBlock, .indentedCode]
        return comment.matches(in: s as String, range: NSRange(location: 0, length: s.length)).compactMap {
            let range = $0.range.location..<NSMaxRange($0.range)
            guard range.overlaps(line) else { return nil }
            let inCode = md.tokens(in: range.lowerBound..<(range.lowerBound + 1)).contains {
                code.contains($0.kind)
            }
            return inCode ? nil : range
        }
    }

    private static func merged(_ ranges: [Range<Int>]) -> [Range<Int>] {
        var result: [Range<Int>] = []
        for range in ranges.sorted(by: { $0.lowerBound < $1.lowerBound }) {
            if let last = result.last, range.lowerBound <= last.upperBound {
                result[result.count - 1] = last.lowerBound..<max(last.upperBound, range.upperBound)
            } else {
                result.append(range)
            }
        }
        return result
    }

    /// The offset in the source of the shown character `index`; with `after`, of the place behind it (the end of a word
    /// is behind its last character, not where the next shown character starts, after the markup that may be between).
    func sourceOffset(ofShown index: Int, after: Bool = false) -> Int {
        var remaining = max(index, 0)
        for piece in pieces {
            if remaining < piece.length { return piece.source + remaining + (after ? 1 : 0) }
            remaining -= piece.length
        }
        return pieces.last.map { $0.source + $0.length } ?? 0
    }

    /// The words of the shown text, in order (what the page finds in the line as well, see `Web/test/fixtures`).
    var words: [String] {
        guard let expression = Self.words else { return [] }
        return expression.matches(in: text as String, range: NSRange(location: 0, length: text.length))
            .map { text.substring(with: $0.range) }
    }

    /// Where in the source the cursor goes for the `occurrence`-th word `word` of the shown text, `offset` characters
    /// into it; nil when there is no such word.
    func position(ofWord word: String, occurrence: Int, offset: Int) -> Int? {
        guard let words = Self.words else { return nil }
        let found = words.matches(in: text as String, range: NSRange(location: 0, length: text.length))
            .filter { text.substring(with: $0.range) == word }
        guard occurrence >= 0, occurrence < found.count else { return nil }
        let match = found[occurrence].range
        let inside = min(max(offset, 0), match.length)
        if inside == match.length { return sourceOffset(ofShown: match.location + inside - 1, after: true) }
        return sourceOffset(ofShown: match.location + inside)
    }
}
