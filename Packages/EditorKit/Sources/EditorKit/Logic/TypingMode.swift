import Foundation
import MarkdownKit

/// What the software keyboard may do at the caret (docs/03, "Klávesnice na iOS").
public enum TypingMode: Sendable, Equatable {
    /// Ordinary text: autocorrect, capitalization and spell checking as set in the system.
    case prose
    /// Text that a correction would damage (code, frontmatter, targets, tags, dates, attributes, plain files).
    case literal

    /// The mode for typing at the start of `selection`; `nil` while the tokens are out of date (keep the mode).
    public static func at(
        _ selection: NSRange, in text: NSString, syntax: SyntaxModel, isPlainText: Bool
    ) -> TypingMode? {
        if isPlainText { return .literal }
        guard !syntax.needsRecompute else { return nil }
        let caret = min(max(selection.location, 0), text.length)
        let line = text.lineRange(for: NSRange(location: caret, length: 0))
        let range = line.location..<NSMaxRange(line)
        switch syntax.lineKind(in: range) {
        case .code, .frontmatter: return .literal
        case .plain, .table: break
        }
        // Typing at the end of a token still belongs to it (`#tag|`), before its first character it does not.
        let tokens = syntax.tokens(in: range)
        let inToken = tokens.contains { token in
            isLiteral(token.kind) && token.range.lowerBound < caret && caret <= token.range.upperBound
        }
        if inToken { return .literal }
        let before = text.substring(with: NSRange(location: line.location, length: caret - line.location))
        let open = withoutFinished(before, from: line.location, tokens: tokens)
        return isUnfinished(open) || startsLiteralWord(before) ? .literal : .prose
    }

    /// `before` with the constructs that are complete before the caret blanked out: what is in them (a `(` in a
    /// destination, a `{` in code) leaves nothing open.
    private static func withoutFinished(_ before: String, from lineStart: Int, tokens: [Token]) -> [UInt16] {
        var units = Array(before.utf16)
        for token in tokens {
            switch token.kind {
            case .link, .image, .wikilink, .embed, .inlineCode, .math, .url, .inlineHTML:
                let start = token.range.lowerBound - lineStart
                let end = token.range.upperBound - lineStart
                guard start >= 0, end <= units.count else { continue }
                units.replaceSubrange(start..<end, with: repeatElement(UInt16(UInt8(ascii: "x")), count: end - start))
            default: break
            }
        }
        return units
    }

    private static func isLiteral(_ kind: TokenKind) -> Bool {
        switch kind {
        case .inlineCode, .math, .linkTarget, .url, .tag, .date, .badgeAttributes, .blockID, .inlineHTML: true
        default: false
        }
    }

    /// Whether the line before the caret leaves a code span, a wikilink target, a link destination, `{`, an HTML
    /// tag or a formula open: while it is typed the tokenizer has no token for it yet.
    private static func isUnfinished(_ units: [UInt16]) -> Bool {
        var open = Open()
        var index = 0
        while index < units.count {
            index = open.read(units, at: index)
        }
        return open.isAny
    }

    /// What the line has opened and not closed so far.
    private struct Open {
        private var fence = 0
        private var wikiTarget = false
        private var parentheses = 0
        private var braces = 0
        private var math = false
        private var html = false

        var isAny: Bool { fence > 0 || wikiTarget || parentheses > 0 || braces > 0 || math || html }

        /// Reads what starts at `index` and returns the index after it.
        mutating func read(_ units: [UInt16], at index: Int) -> Int {
            func character(_ at: Int) -> Character {
                at >= 0 && at < units.count ? Character(Unicode.Scalar(units[at]) ?? "x") : " "
            }
            let unit = character(index)
            let next = character(index + 1)
            if unit == "`" {
                var end = index
                while character(end) == "`" { end += 1 }
                if fence == 0 { fence = end - index } else if fence == end - index { fence = 0 }
                return end
            }
            guard fence == 0 else { return index + 1 }
            if html {
                html = unit != ">"
                return index + 1
            }
            switch (unit, next) {
            case ("\\", _): return index + 2
            case ("$", "$"):
                math.toggle()
                return index + 2
            case ("$", _):
                if math {
                    math = false
                } else {
                    math = Open.opensMath(
                        after: character(index - 1), before: next, isLast: index + 1 == units.count)
                }
            // A tag, closing tag or comment (`a < b` is text).
            case ("<", _) where next.isLetter || next == "/" || next == "!":
                html = true
            case ("[", "["):
                wikiTarget = true
                return index + 2
            case ("]", "("):
                parentheses = 1
                return index + 2
            default: count(unit)
            }
            return index + 1
        }

        private mutating func count(_ unit: Character) {
            switch unit {
            case "|", "]": wikiTarget = false
            case "(" where parentheses > 0: parentheses += 1
            case ")" where parentheses > 0: parentheses -= 1
            case "{": braces += 1
            case "}" where braces > 0: braces -= 1
            default: break
            }
        }

        /// Whether a `$` may open a formula: at a boundary and not followed by a space, a digit (a price) or `{`.
        private static func opensMath(after: Character, before next: Character, isLast: Bool) -> Bool {
            guard after.isWhitespace || after == "(" else { return false }
            return isLast || !(next.isWhitespace || next.isNumber || next == "{")
        }
    }

    /// Whether the word at the caret is a tag, a date or an address that is still being typed.
    private static func startsLiteralWord(_ before: String) -> Bool {
        let last = before.split(omittingEmptySubsequences: false, whereSeparator: \.isWhitespace).last ?? ""
        let word = last.drop { "([\"'„“".contains($0) }.lowercased()
        return word.hasPrefix("#") || word.hasPrefix("@") || word.hasPrefix("www.") || word.contains("://")
    }
}
