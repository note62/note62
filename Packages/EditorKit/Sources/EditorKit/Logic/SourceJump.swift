import Foundation
import MarkdownKit

/// Where the editor goes when the preview points at a place of the source (docs/04, "Výběr a vstup do editace"):
/// the range of some lines, or the cursor at the word that was clicked. Pure functions of the text.
enum SourceJump {
    /// The offset of the first character of the 0-based `line`. A line beyond the end gives the last line (an empty
    /// line after a final line break is not a line to go to).
    static func lineStart(_ line: Int, in text: NSString) -> Int {
        var start = 0
        var current = 0
        while current < max(0, line) {
            let next = text.range(of: "\n", range: NSRange(location: start, length: text.length - start))
            guard next.location != NSNotFound, next.location + 1 < text.length else { break }
            start = next.location + 1
            current += 1
        }
        return start
    }

    /// The characters of the lines `lines` (0-based, inclusive), with the line break of the last one.
    static func range(ofLines lines: ClosedRange<Int>, in text: NSString) -> NSRange {
        let start = lineStart(lines.lowerBound, in: text)
        let lastStart = max(start, lineStart(lines.upperBound, in: text))
        let end = NSMaxRange(text.lineRange(for: NSRange(location: lastStart, length: 0)))
        return NSRange(location: start, length: end - start)
    }

    /// The 0-based line the character at `location` is on.
    static func line(at location: Int, in text: NSString) -> Int {
        var count = 0
        var from = 0
        let end = min(max(location, 0), text.length)
        while from < end {
            let next = text.range(of: "\n", range: NSRange(location: from, length: end - from))
            if next.location == NSNotFound { break }
            count += 1
            from = next.location + 1
        }
        return count
    }

    /// Where the cursor goes for a click in the preview: on `line`, in the `occurrence`-th (0-based) whole word `word`
    /// of that line, `offset` characters into it. The preview shows the text without its markup, so a word that is
    /// not found (it came from a link address, an entity, a table) leaves the cursor at the start of the line.
    static func caret(line: Int, word: String?, occurrence: Int, offset: Int, in text: NSString) -> Int {
        let start = lineStart(line, in: text)
        guard let word, !word.isEmpty else { return start }
        var end = NSMaxRange(text.lineRange(for: NSRange(location: start, length: 0)))
        while end > start, [10, 13].contains(text.character(at: end - 1)) { end -= 1 }
        let addresses = hiddenLinkParts(in: NSRange(location: start, length: end - start), of: text)
        var from = start
        var seen = 0
        while from < end {
            let found = text.range(
                of: word, options: [.literal], range: NSRange(location: from, length: end - from))
            if found.location == NSNotFound { break }
            // the address of a link is not shown by the preview: its words are not counted
            if isWhole(found, in: text), !addresses.contains(where: { NSIntersectionRange($0, found).length > 0 }) {
                if seen == occurrence { return found.location + min(max(offset, 0), found.length) }
                seen += 1
            }
            from = found.location + 1
        }
        return start
    }

    /// The parts of links in `range` that the preview does not show: the `(address)` of `[text](address)` and the
    /// target before the `|` of an aliased wikilink. They come from the links of the document model (`MarkdownKit`),
    /// so what is code (inline or a block) or a comment, where the text of a link is shown as written, has none.
    private static func hiddenLinkParts(in range: NSRange, of text: NSString) -> [NSRange] {
        guard
            text.range(of: "](", range: range).location != NSNotFound
                || text.range(of: "|", range: range).location != NSNotFound
        else { return [] }
        var parts: [NSRange] = []
        for link in MarkdownDocument(text as String).links {
            let whole = link.location.nsRange
            guard NSIntersectionRange(whole, range).length > 0 else { continue }
            switch link.kind {
            case .markdown, .image:
                // from the `(` after the label to the end of the link
                let open = text.range(of: "](", options: [.literal], range: whole)
                guard open.location != NSNotFound else { continue }
                parts.append(NSRange(location: open.location + 1, length: NSMaxRange(whole) - open.location - 1))
            case .wikilink, .embed:
                // the target is hidden only behind an alias: `[[target|alias]]`
                guard let target = link.targetRange, let alias = link.textRange else { continue }
                parts.append(NSRange(location: target.lowerBound, length: alias.lowerBound - target.lowerBound))
            }
        }
        return parts
    }

    /// A word of its own, not a part of a longer one (`slovo` in `slovo2` or `přeslovo` is not the word).
    private static func isWhole(_ range: NSRange, in text: NSString) -> Bool {
        !continues(from: range.location, step: -1, in: text) && !continues(from: NSMaxRange(range), step: 1, in: text)
    }

    /// Does a word go on next to the word, at `index` (the first character after it, or before it for a negative
    /// `step`)? A letter or a number does. A run of underscores does only when a letter or a number follows it
    /// (`snake_case`, `a__b`): at the edge of the word it is the mark of emphasis (`_word_`, `__word__`), which the
    /// preview does not show.
    private static func continues(from index: Int, step: Int, in text: NSString) -> Bool {
        var at = index
        while let next = step < 0 ? scalar(endingAt: at, in: text) : scalar(startingAt: at, in: text) {
            if next == "_" {
                at += step
                continue
            }
            return isWordCharacter(next)
        }
        return false
    }

    /// The Unicode scalar that ends at `index` (a pair of surrogates is one scalar), nil at the start.
    private static func scalar(endingAt index: Int, in text: NSString) -> Unicode.Scalar? {
        guard index > 0 else { return nil }
        let unit = text.character(at: index - 1)
        if UTF16.isTrailSurrogate(unit), index > 1, UTF16.isLeadSurrogate(text.character(at: index - 2)) {
            return combine(lead: text.character(at: index - 2), trail: unit)
        }
        return Unicode.Scalar(UInt32(unit))
    }

    private static func combine(lead: unichar, trail: unichar) -> Unicode.Scalar? {
        Unicode.Scalar(0x10000 + ((UInt32(lead) - 0xD800) << 10) + (UInt32(trail) - 0xDC00))
    }

    /// The Unicode scalar that starts at `index`, nil at the end.
    private static func scalar(startingAt index: Int, in text: NSString) -> Unicode.Scalar? {
        guard index < text.length else { return nil }
        let unit = text.character(at: index)
        if UTF16.isLeadSurrogate(unit), index + 1 < text.length, UTF16.isTrailSurrogate(text.character(at: index + 1)) {
            return combine(lead: unit, trail: text.character(at: index + 1))
        }
        return Unicode.Scalar(UInt32(unit))
    }

    /// A letter or a number, as `[\p{L}\p{N}]` of the page (`Web/src/selection.js`). A combining mark, an emoji and
    /// punctuation are not; an underscore is decided by ``continues(from:step:in:)``.
    private static func isWordCharacter(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.properties.generalCategory {
        case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter,
            .decimalNumber, .letterNumber, .otherNumber:
            return true
        default:
            return false
        }
    }
}
