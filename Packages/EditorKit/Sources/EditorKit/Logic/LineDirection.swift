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
        var units = Array(text.utf16)
        for token in tokens where !isWords(token, among: tokens) {
            let lower = max(token.range.lowerBound, line.location) - line.location
            let upper = min(token.range.upperBound, NSMaxRange(line)) - line.location
            guard lower < upper else { continue }
            // a token starts and ends between characters, so no surrogate pair is cut in half
            for index in lower..<upper { units[index] = 0x20 }
        }
        return TextDirection.of(String(decoding: units, as: UTF16.self)) ?? .leftToRight
    }

    /// Whether the characters of a token are words of the line (the preview counts them).
    private static func isWords(_ token: Token, among tokens: [Token]) -> Bool {
        switch token.kind {
        case .frontmatter, .frontmatterDelimiter, .frontmatterKey, .codeBlock, .codeFence, .codeLanguage,
            .indentedCode, .mathBlock, .comment, .quoteMarker, .calloutMarker, .listMarker, .taskCheckbox,
            .headingMarker, .tableSeparator, .tableDelimiter, .thematicBreak, .toc, .syntaxMarker, .inlineCode, .embed,
            .image, .imageReference, .linkDefinition, .url, .math, .date, .priority, .badgeAttributes, .blockID:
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
