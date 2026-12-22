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
        let isTyped = isUnfinished(open) || isDefinitionTarget(before) || startsLiteralWord(before)
        return isTyped ? .literal : .prose
    }

    /// `before` with the constructs that are complete before the caret blanked out: what is in them (a `(` in a
    /// destination, a `{` in code) leaves nothing open.
    private static func withoutFinished(_ before: String, from lineStart: Int, tokens: [Token]) -> [UInt16] {
        var units = Array(before.utf16)
        for token in tokens {
            switch token.kind {
            case .link, .image, .wikilink, .embed, .linkReference, .imageReference, .footnoteReference, .inlineCode,
                .math, .url, .inlineHTML:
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

    /// The one rule for constructs that are still typed, which have no token yet: something was opened before
    /// the caret and not closed. The stack holds what each open construct waits for.
    private static func isUnfinished(_ units: [UInt16]) -> Bool {
        let characters = units.map { Character(Unicode.Scalar($0) ?? "x") }
        var closers: [String] = []
        var index = 0
        while index < characters.count {
            index = read(characters, at: index, closers: &closers)
        }
        return !closers.isEmpty
    }

    /// Where a construct starts and what closes it. A link or image target (`](`, `][`, `[[`), a footnote name,
    /// a callout type, attributes. `[[` is before `](`, so that the target of a wikilink wins.
    private static let openers: [(start: String, closer: String)] = [
        ("[[", "]]"), ("](", ")"), ("][", "]"), ("[^", "]"), ("[!", "]"), ("{", "}"),
    ]

    /// Reads what starts at `index`, updates `closers` and returns the index after it.
    private static func read(_ text: [Character], at index: Int, closers: inout [String]) -> Int {
        func character(_ at: Int) -> Character { text.indices.contains(at) ? text[at] : " " }
        func starts(_ part: String) -> Bool {
            part.enumerated().allSatisfy { character(index + $0.offset) == $0.element }
        }
        let unit = text[index]
        let top = closers.last
        // Inside code only the same run of backticks counts.
        if unit == "`" {
            var end = index
            while character(end) == "`" { end += 1 }
            let run = String(text[index..<end])
            if top == run { closers.removeLast() } else if top?.first != "`" { closers.append(run) }
            return end
        }
        if top?.first == "`" { return index + 1 }
        if unit == "\\" { return index + 2 }
        if let top, starts(top) {
            closers.removeLast()
            return index + top.count
        }
        // Nothing opens inside a formula or a tag.
        if top == "$" || top == "$$" || top == ">" { return index + 1 }
        // The text of a wikilink after `|` is prose.
        if top == "]]", unit == "|" {
            closers.removeLast()
        } else if let opener = openers.first(where: { starts($0.start) }) {
            closers.append(opener.closer)
            return index + opener.start.count
        } else if starts("$$") {
            closers.append("$$")
            return index + 2
        } else if unit == "(", top == ")" {
            closers.append(")")
        } else if unit == "$" ? opensMath(text, at: index) : unit == "<" && opensTag(character(index + 1)) {
            closers.append(unit == "$" ? "$" : ">")
        }
        return index + 1
    }

    /// A tag, closing tag, comment or autolink (`a < b` is text).
    private static func opensTag(_ next: Character) -> Bool { next.isLetter || next == "/" || next == "!" }

    /// Whether a `$` may open a formula: at a boundary and not followed by a space, a digit (a price) or `{`.
    private static func opensMath(_ text: [Character], at index: Int) -> Bool {
        guard index == 0 || text[index - 1].isWhitespace || text[index - 1] == "(" else { return false }
        guard index + 1 < text.count else { return true }
        let next = text[index + 1]
        return !(next.isWhitespace || next.isNumber || next == "{")
    }

    /// Whether the caret is at the destination of a link definition (`[label]: url`); a footnote is prose.
    private static func isDefinitionTarget(_ before: String) -> Bool {
        before.range(of: #"^ {0,3}\[[^\]^][^\]]*\]:\s*\S*$"#, options: .regularExpression) != nil
    }

    /// Whether the word at the caret is a tag, a date, a block ID or an address that is still being typed.
    private static func startsLiteralWord(_ before: String) -> Bool {
        let last = before.split(omittingEmptySubsequences: false, whereSeparator: \.isWhitespace).last ?? ""
        let word = last.drop { "([\"'„“".contains($0) }.lowercased()
        return ["#", "^", "www."].contains { word.hasPrefix($0) } || word.contains("@") || word.contains("://")
    }
}
