import Foundation

@testable import MarkdownKit

/// `kind 'text'` for every token, in token order.
func dump(_ text: String, filter: ((TokenKind) -> Bool)? = nil) -> [String] {
    let units = Array(text.utf16)
    return MarkdownTokenizer(text).tokens.filter { filter?($0.kind) ?? true }.map { token in
        let piece = String(decoding: units[token.range], as: UTF16.self)
            .replacingOccurrences(of: "\n", with: "\\n").replacingOccurrences(of: "\r", with: "\\r")
        return "\(token.kind) '\(piece)'"
    }
}

/// The text of every token of exactly this kind.
func texts(_ text: String, _ kind: TokenKind) -> [String] {
    let units = Array(text.utf16)
    return MarkdownTokenizer(text).tokens.filter { $0.kind == kind }.map {
        String(decoding: units[$0.range], as: UTF16.self)
    }
}

/// The kinds of all tokens whose text is exactly `piece` (first occurrence ignored if absent).
func kinds(_ text: String, of piece: String) -> [TokenKind] {
    let units = Array(text.utf16)
    return MarkdownTokenizer(text).tokens.filter { String(decoding: units[$0.range], as: UTF16.self) == piece }
        .map(\.kind)
}

/// Deterministic random numbers for the tests.
struct SplitMix64: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

/// Snippets that change the block context or are special for the inline scanner.
let pieces: [String] = [
    "```", "~~~", "````", "> ", ">", "- ", "* ", "1. ", "- [ ] ", "- [x] ", "%%", "---", "...", "\n", "\n", "\n",
    "\r\n", "\r",
    "|", "| --- |", "| a | b |", "**", "*", "_", "~~", "==", "`", "``", "[[", "]]", "![[", "[", "](", ")", "#tag", "# ",
    "## ",
    "@2026-12-11", "@2026-12-11 09:30", "!!", "^id", " ^id", "\t", "    ", "  ", " ", "$", "${toc}", "[!note]",
    "[!tip]-",
    "{.badge .green}", "https://e.com/a#b", "<", ">", "\\", "😀", "é", "e\u{301}", "𝒜", "text", "word ", "x", "\u{FEFF}",
    // Reference links, footnotes, setext headings, math blocks, raw HTML, bare addresses.
    "[foo]", "[Foo]: /url", "[foo]: /url \"t\"", "[a][foo]", "![foo][]", "[^1]", "[^1]: note", "===", "$$", "$$x$$",
    "<a href=\"", "\">", "www.e.org", "a@b.cz", "mailto:a@b.cz", "<https://e.com>", "<a@b.cz>",
    // Labels of definitions that change, brackets inside brackets, an unclosed `$$`, a definition and Note62 syntax.
    "[a [b] c][r]", "[b]: /u", "[r]: /u", "[R]: /u", "[b", "$$$", "$$ x", "- [x]: no", "[S]: [[K]]", "[x]: #p",
    "[^a b]",
    "[a ![b][c] d][e]", "[c]: /i", "[e]: /e",
    // Lazy continuation lines, `)` lists, ordered lists that start with another number, quotes of another width.
    "1) ", "2. ", "10) ", "> > ", ">>", "lazy ", "   ",
    // Definitions over lines: the destination and the title on the lines after `[label]:`.
    "[foo]:", "[b]: ", "[d]:\n", "/url", "<my url>", "\"title\"", "'the title'", "(t)", "\n  /u\n", "\n\"t\"\n",
]

func randomText(_ rng: inout SplitMix64, count: Int) -> String {
    var text = ""
    for _ in 0..<count { text += pieces.randomElement(using: &rng) ?? "" }
    return text
}

/// A random edit at scalar boundaries; returns the UTF-16 range and the replacement.
func randomEdit(in text: String, _ rng: inout SplitMix64) -> (range: Range<Int>, replacement: String) {
    let scalars = Array(text.unicodeScalars)
    let a = Int.random(in: 0...scalars.count, using: &rng)
    let b = Bool.random(using: &rng) ? a : min(scalars.count, a + Int.random(in: 0...6, using: &rng))
    func utf16Offset(_ index: Int) -> Int { scalars[..<index].reduce(0) { $0 + String($1).utf16.count } }
    let replacement =
        Int.random(in: 0..<4, using: &rng) == 0 ? "" : randomText(&rng, count: Int.random(in: 1...3, using: &rng))
    return (utf16Offset(a)..<utf16Offset(b), replacement)
}

/// Replaces a UTF-16 range in a string.
func applying(_ edit: (range: Range<Int>, replacement: String), to text: String) -> String {
    var units = Array(text.utf16)
    units.replaceSubrange(edit.range, with: Array(edit.replacement.utf16))
    return String(decoding: units, as: UTF16.self)
}

/// What an editor keeps: the tokens, updated only from what `Update` reports.
struct TokenMirror {
    var tokens: Set<Token>

    init(_ tokenizer: MarkdownTokenizer) { tokens = Set(tokenizer.tokens) }

    mutating func apply(edit range: Range<Int>, replacementLength: Int, _ update: MarkdownTokenizer.Update) {
        let delta = replacementLength - range.count
        tokens = Set(
            tokens.compactMap { token -> Token? in
                if token.range.upperBound <= range.lowerBound { return token }
                if token.range.lowerBound >= range.upperBound {
                    return Token(
                        kind: token.kind,
                        range: (token.range.lowerBound + delta)..<(token.range.upperBound + delta))
                }
                return nil
            })
        apply(update)
    }

    mutating func apply(_ update: MarkdownTokenizer.Update) {
        tokens = tokens.filter {
            !($0.range.lowerBound >= update.range.lowerBound && $0.range.upperBound <= update.range.upperBound)
        }
        tokens.formUnion(update.tokens)
    }
}
