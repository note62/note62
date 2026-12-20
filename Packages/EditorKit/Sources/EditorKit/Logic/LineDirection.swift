import Foundation
import MarkdownKit

/// The direction of a line of the editor (docs/03, "Text direction"): the rule of the preview (`TextDirection`) over
/// the words the line shows. Markers, code, formulas, addresses and the hidden target of a wikilink are not words.
enum LineDirection {
    /// The direction of `line`, or `nil` when the line has no letter written right to left: such a line keeps the
    /// layout it always had. A line whose right-to-left letters are all in code or markup is left to right.
    /// - Parameter tokens: the tokens that overlap the line (more do no harm).
    static func direction(of line: NSRange, in string: NSString, tokens: [Token]) -> TextDirection? {
        let text = string.substring(with: line)
        guard TextDirection.hasRightToLeftLetter(text) else { return nil }
        // what each character is: a word, a gap between words (code, an address) or nothing (a delimiter)
        var marks = Array(repeating: Mark.word, count: text.utf16.count)
        func mark(_ range: Range<Int>, _ value: Mark) {
            let lower = max(range.lowerBound, line.location) - line.location
            let upper = min(range.upperBound, NSMaxRange(line)) - line.location
            // a token starts and ends between characters, so no surrogate pair is cut in half
            if lower < upper { for index in lower..<upper { marks[index] = value } }
        }
        // a Markdown link shows only its label: its destination and its title are not words
        for link in tokens where link.kind == .link {
            let labels = tokens.filter { $0.kind == .linkText && link.range.contains($0.range.lowerBound) }
            guard !labels.isEmpty else { continue }
            mark(link.range, .gap)
            for label in labels { mark(label.range, .word) }
        }
        for token in tokens where !isWords(token, among: tokens) {
            // emphasis delimiters, backticks, brackets and inline HTML tags join what is around them (`ש**לו**ם` and
            // `ש<b>לו</b>ם` are one word, as in the preview)
            let joins = token.kind == .syntaxMarker || token.kind == .inlineHTML
            mark(token.range, joins ? .none : .gap)
        }
        let source = Array(text.utf16)
        // a wikilink without a text shows its target and its fragment apart (`Note > Heading`)
        for token in tokens where token.kind == .linkTarget && isWords(token, among: tokens) {
            for index in token.range where index >= line.location && index < NSMaxRange(line) {
                if source[index - line.location] == 0x23 { marks[index - line.location] = .gap }
            }
        }
        var units: [UInt16] = []
        units.reserveCapacity(marks.count)
        var index = 0
        while index < source.count {
            switch marks[index] {
            case .word:
                // a character reference is the character it stands for (`&amp;` is `&`)
                if source[index] == 0x26, let (length, character) = reference(in: source, marks: marks, at: index) {
                    units.append(contentsOf: character)
                    index += length
                    continue
                }
                units.append(source[index])
            case .gap: units.append(0x20)
            case .none: break
            }
            index += 1
        }
        return TextDirection.of(String(decoding: units, as: UTF16.self)) ?? .leftToRight
    }

    /// The HTML character reference that starts with the `&` at `start` in the words of a line: its length and what
    /// it counts as. A numeric reference is its character; a named one counts as punctuation (`&amp;`, `&nbsp;`,
    /// `&eacute;` alike), so it never makes a word.
    private static func reference(in source: [UInt16], marks: [Mark], at start: Int) -> (Int, [UInt16])? {
        var end = start + 1
        while end < source.count, end - start <= 33, marks[end] == .word {
            let unit = source[end]
            if unit == 0x3B { break }
            let isName =
                (unit >= 0x30 && unit <= 0x39) || (unit >= 0x41 && unit <= 0x5A) || (unit >= 0x61 && unit <= 0x7A)
            guard isName || (unit == 0x23 && end == start + 1) else { return nil }
            end += 1
        }
        guard end < source.count, source[end] == 0x3B, end > start + 1 else { return nil }
        let name = String(decoding: source[(start + 1)..<end], as: UTF16.self)
        guard name.hasPrefix("#") else { return name.first?.isLetter == true ? (end - start + 1, [0x26]) : nil }
        let digits = name.dropFirst()
        let hex = digits.first == "x" || digits.first == "X"
        guard let value = UInt32(hex ? String(digits.dropFirst()) : String(digits), radix: hex ? 16 : 10),
            let scalar = Unicode.Scalar(value)
        else { return nil }
        return (end - start + 1, Array(String(Character(scalar)).utf16))
    }

    private enum Mark {
        case word, gap, none
    }

    /// Whether the characters of a token are words of the line (the preview counts them).
    private static func isWords(_ token: Token, among tokens: [Token]) -> Bool {
        switch token.kind {
        case .frontmatter, .frontmatterDelimiter, .frontmatterKey, .codeBlock, .codeFence, .codeLanguage,
            .indentedCode, .mathBlock, .comment, .quoteMarker, .calloutMarker, .listMarker, .taskCheckbox,
            .headingMarker, .tableSeparator, .tableDelimiter, .thematicBreak, .toc, .syntaxMarker, .inlineCode, .embed,
            .image, .imageReference, .linkDefinition, .footnoteReference, .inlineHTML, .url, .math, .date, .priority,
            .badgeAttributes, .blockID:
            return false
        case .linkTarget:
            // the target of a wikilink is what it shows unless it has a text after `|`; any other target is an address
            guard let link = tokens.first(where: { $0.kind == .wikilink && $0.range.contains(token.range.lowerBound) })
            else { return false }
            return !tokens.contains { $0.kind == .linkText && link.range.contains($0.range.lowerBound) }
        default:
            return true
        }
    }
}
