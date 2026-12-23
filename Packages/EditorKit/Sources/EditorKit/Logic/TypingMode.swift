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
        return isTyped || isInOpenBlock(text, line: line, syntax: syntax) ? .literal : .prose
    }

    /// Whether the line continues a `$$` block or a frontmatter that is not closed yet: the tokenizer reads both
    /// as plain text then. Neither reaches past a blank line, so that a stray `$$` or a rule at the start of a
    /// note does not take the keyboard from the rest of it, and a block ends with its quote or list item.
    private static func isInOpenBlock(_ text: NSString, line caretLine: NSRange, syntax: SyntaxModel) -> Bool {
        var start = caretLine.location
        // The least nesting of the lines from here to the caret.
        var least = nesting(of: text.substring(with: caretLine))
        // Bounded: this runs for every move of the caret.
        for _ in 0..<200 where start > 0 {
            let line = text.lineRange(for: NSRange(location: start - 1, length: 0))
            let content = text.substring(with: line)
            if content.trimmingCharacters(in: CharacterSet(charactersIn: ">").union(.whitespacesAndNewlines)).isEmpty {
                return false
            }
            start = line.location
            let found = nesting(of: content)
            // A line of a closed block has its tokens.
            if syntax.lineKind(in: start..<NSMaxRange(line)) == .plain {
                if start == 0, content.trimmingCharacters(in: .whitespacesAndNewlines) == "---" { return true }
                let opening = #"^[ \t>]*(?:(?:[-*+]|\d{1,9}[.)])[ \t]+)?\$\$(?!.*\$\$)"#
                // The lines below stay in the quote and as deep as the text of the line that opened the block.
                let holds = least.quotes >= found.quotes && least.indent >= found.text
                if holds, content.range(of: opening, options: .regularExpression) != nil { return true }
            }
            least.quotes = min(least.quotes, found.quotes)
            least.indent = min(least.indent, found.indent)
        }
        return false
    }

    /// The number of quote markers of a line, the indent after them and the column where its text starts (past a
    /// list marker).
    private struct Nesting {
        var quotes: Int
        var indent: Int
        let text: Int
    }

    private static func nesting(of line: String) -> Nesting {
        var rest = Substring(line)
        var quotes = 0
        while let marker = rest.range(of: #"^ {0,3}> ?"#, options: .regularExpression) {
            rest = rest[marker.upperBound...]
            quotes += 1
        }
        let indent = rest.prefix { $0 == " " || $0 == "\t" }.count
        let marker = #"^[ \t]*(?:(?:[-*+]|\d{1,9}[.)])[ \t]+)?"#
        let end = rest.range(of: marker, options: .regularExpression)?.upperBound ?? rest.startIndex
        return Nesting(quotes: quotes, indent: indent, text: rest.distance(from: rest.startIndex, to: end))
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
        if let next = readQuoted(text, at: index, closers: &closers) { return next }
        // Inside code only the same run of backticks counts.
        if unit == "`" {
            var end = index
            while character(end) == "`" { end += 1 }
            let run = String(text[index..<end])
            if top == run { closers.removeLast() } else if top?.first != "`" { closers.append(run) }
            return end
        }
        if top?.first == "`" { return index + 1 }
        // In a table the alias of a wikilink is separated by `\|`.
        if top == "]]", unit == "\\", character(index + 1) == "|" {
            closers.removeLast()
            return index + 2
        }
        if unit == "\\" { return index + 2 }
        if let top, starts(top) {
            closers.removeLast()
            return index + top.count
        }
        // Nothing opens inside a formula or a tag.
        if top == "$" || top == "$$" || top == ">" || top == "-->" { return index + 1 }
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
            closers.append(unit == "$" ? "$" : starts("<!--") ? "-->" : ">")
        }
        return index + 1
    }

    /// A quoted attribute value of a tag: only its own quote ends it, a `>` in it does not end the tag. Returns
    /// the index after `index` when the character belongs to one, otherwise `nil`.
    private static func readQuoted(_ text: [Character], at index: Int, closers: inout [String]) -> Int? {
        let unit = text[index]
        switch closers.last {
        case "\"", "'":
            if closers.last == String(unit) { closers.removeLast() }
        case ">" where unit == "\"" || unit == "'":
            guard text[..<index].last(where: { !$0.isWhitespace }) == "=" else { return nil }
            closers.append(String(unit))
        default:
            return nil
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
