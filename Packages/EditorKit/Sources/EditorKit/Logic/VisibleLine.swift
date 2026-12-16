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

    /// The kinds of token that are only syntax: nothing of them is shown.
    private static let syntax: Set<TokenKind> = [
        .syntaxMarker, .comment, .listMarker, .quoteMarker, .headingMarker, .calloutMarker, .blockID,
    ]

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
            if syntax.contains(token.kind) || isTaskCheckbox(token.kind) {
                hide(token.range)
                continue
            }
            switch token.kind {
            case .image, .embed:
                // a picture has no text of the page, and an embedded note brings content of its own that belongs to no
                // line of this one (a file or an unresolved embed shows its name, which the line cannot tell apart)
                hide(token.range)
            case .link:
                // only the label of a link is shown: everything else of it, the address too, is not
                let label = inside(token, tokens, kind: .linkText)
                hide(token.range.lowerBound..<(label?.lowerBound ?? token.range.upperBound))
                if let label { hide(label.upperBound..<token.range.upperBound) }
            case .wikilink:
                // the target is not shown when the link has an alias (`[[target|alias]]`)
                let alias = inside(token, tokens, kind: .linkText)
                if alias != nil, let target = inside(token, tokens, kind: .linkTarget) { hide(target) }
            default:
                break
            }
        }
        return merged(hidden)
    }

    private static func isTaskCheckbox(_ kind: TokenKind) -> Bool {
        if case .taskCheckbox = kind { return true }
        return false
    }

    /// The range of the first token of `kind` that lies inside `outer`.
    private static func inside(_ outer: Token, _ tokens: [Token], kind: TokenKind) -> Range<Int>? {
        tokens.first {
            $0.kind == kind && $0.range.lowerBound >= outer.range.lowerBound
                && $0.range.upperBound <= outer.range.upperBound
        }?.range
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
