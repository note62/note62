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
        let inToken = syntax.tokens(in: range).contains { token in
            isLiteral(token.kind) && token.range.lowerBound < caret && caret <= token.range.upperBound
        }
        if inToken { return .literal }
        let before = text.substring(with: NSRange(location: line.location, length: caret - line.location))
        return isUnfinished(before) || startsLiteralWord(before) ? .literal : .prose
    }

    private static func isLiteral(_ kind: TokenKind) -> Bool {
        switch kind {
        case .inlineCode, .math, .linkTarget, .url, .tag, .date, .badgeAttributes, .blockID, .inlineHTML: true
        default: false
        }
    }

    /// Whether the line before the caret leaves a code span, a wikilink target, a link destination or `{` open:
    /// while it is typed the tokenizer has no token for it yet.
    private static func isUnfinished(_ before: String) -> Bool {
        let units = Array(before.utf16)
        var fence = 0
        var wikiTarget = false
        var parentheses = 0
        var braces = 0
        var index = 0
        func matches(_ first: Character, _ second: Character) -> Bool {
            index + 1 < units.count && units[index] == first.utf16.first && units[index + 1] == second.utf16.first
        }
        while index < units.count {
            let unit = Character(Unicode.Scalar(units[index]) ?? " ")
            if unit == "`" {
                var end = index
                while end < units.count, units[end] == units[index] { end += 1 }
                if fence == 0 { fence = end - index } else if fence == end - index { fence = 0 }
                index = end
                continue
            }
            if fence == 0 {
                if unit == "\\" {
                    index += 2
                    continue
                }
                if matches("[", "[") {
                    wikiTarget = true
                    index += 2
                    continue
                }
                if matches("]", "(") {
                    parentheses = 1
                    index += 2
                    continue
                }
                if unit == "|" || unit == "]" { wikiTarget = false }
                if parentheses > 0, unit == "(" { parentheses += 1 }
                if parentheses > 0, unit == ")" { parentheses -= 1 }
                if unit == "{" { braces += 1 }
                if unit == "}", braces > 0 { braces -= 1 }
            }
            index += 1
        }
        return fence > 0 || wikiTarget || parentheses > 0 || braces > 0
    }

    /// Whether the word at the caret is a tag, a date or an address that is still being typed.
    private static func startsLiteralWord(_ before: String) -> Bool {
        let last = before.split(omittingEmptySubsequences: false, whereSeparator: \.isWhitespace).last ?? ""
        let word = last.drop { "([\"'„“".contains($0) }.lowercased()
        return word.hasPrefix("#") || word.hasPrefix("@") || word.hasPrefix("www.") || word.contains("://")
    }
}
