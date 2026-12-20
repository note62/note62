import Testing

@testable import MarkdownKit

@Test func emphasis() {
    #expect(texts("**b** *i* _i_ __b__ ~~s~~ ==h==", .strong) == ["**b**", "__b__"])
    #expect(texts("**b** *i* _i_ __b__ ~~s~~ ==h==", .emphasis) == ["*i*", "_i_"])
    #expect(texts("~~s~~ ==h==", .strikethrough) == ["~~s~~"])
    #expect(texts("~~s~~ ==h==", .highlight) == ["==h=="])
    #expect(texts("***both***", .strong) == ["**both**"])
    #expect(texts("***both***", .emphasis) == ["***both***"])
    // Intraword underscores are not emphasis, asterisks are.
    #expect(texts("snake_case_name a*b*c", .emphasis) == ["*b*"])
    // Unclosed and spaced delimiters are plain text.
    #expect(texts("==open and a == b == c and ~~x", .highlight).isEmpty)
    #expect(texts("2 * 3 * 4 and ~~ x ~~", .emphasis).isEmpty)
    #expect(texts("2 * 3 * 4 and ~~ x ~~", .strikethrough).isEmpty)
    // Escaped delimiters.
    #expect(texts("\\*not\\* \\==x==", .emphasis).isEmpty)
    #expect(texts("\\*not\\* \\==x==", .highlight).isEmpty)
    // Delimiters inside code, links and URLs do nothing.
    #expect(texts("`*a*` [*a*](u) https://x.org/*a*/", .emphasis) == ["*a*"])  // only the label of the link
    // Emphasis around other elements.
    #expect(texts("**[[Note]] and #tag**", .strong) == ["**[[Note]] and #tag**"])
    #expect(texts("**a** **b**", .strong) == ["**a**", "**b**"])
    #expect(texts("a**b", .strong).isEmpty)
}

@Test func inlineCode() {
    #expect(texts("`a` ``b`c`` ```d``e```", .inlineCode) == ["`a`", "``b`c``", "```d``e```"])
    #expect(texts("`unclosed", .inlineCode).isEmpty)
    #expect(texts("``a` b", .inlineCode).isEmpty)
    #expect(texts("\\`a` b", .inlineCode).isEmpty)
    #expect(texts("`#a @2026-12-11 [[x]]`", .tag).isEmpty)
    #expect(texts("`#a @2026-12-11 [[x]]`", .date).isEmpty)
    #expect(texts("`#a @2026-12-11 [[x]]`", .wikilink).isEmpty)
}

@Test func wikilinks() {
    #expect(texts("[[Note]] [[A|text]] [[A#H]] [[A#^id|t]] [[ spaced ]]", .wikilink).count == 5)
    #expect(texts("[[A#H|text]]", .linkTarget) == ["A#H"])
    #expect(texts("[[A#H|text]]", .linkText) == ["text"])
    #expect(texts("[[A\\|text]]", .linkTarget) == ["A"])
    #expect(texts("[[A\\|text]]", .linkText) == ["text"])
    #expect(texts("![[img.png|300]] ![[Note#H]]", .embed) == ["![[img.png|300]]", "![[Note#H]]"])
    #expect(texts("[[]] [[unclosed", .wikilink).isEmpty)
    #expect(texts("[[a [[b]]", .wikilink) == ["[[b]]"])
    #expect(texts("\\[[a]]", .wikilink).isEmpty)
    // No tags or emphasis inside.
    #expect(texts("[[A#H]] [[a *b* #c]]", .tag).isEmpty)
    #expect(texts("[[a *b* c]]", .emphasis).isEmpty)
}

@Test func markdownLinks() {
    #expect(texts("[t](u) ![a](i.png)", .link) == ["[t](u)"])
    #expect(texts("[t](u) ![a](i.png)", .image) == ["![a](i.png)"])
    #expect(texts("[a](http://x.org/(b)c) d", .link) == ["[a](http://x.org/(b)c)"])
    #expect(texts("[a](http://x.org/\\)c) d", .link) == ["[a](http://x.org/\\)c)"])
    #expect(texts("[a [b] c](u)", .linkText) == ["a [b] c"])
    #expect(texts("[a \\] b](u)", .link) == ["[a \\] b](u)"])
    #expect(texts("[a `]` b](u)", .link) == ["[a `]` b](u)"])
    #expect(texts("[t](<a b.md> \"title\")", .linkTarget) == ["a b.md"])
    #expect(texts("[t](a.md \"title\")", .linkTarget) == ["a.md"])
    #expect(texts("[text] (u) [x]", .link).isEmpty)
    #expect(texts("[unclosed](a.md", .link).isEmpty)
    // Tags and dates are not found in links.
    #expect(texts("[#tag @2026-12-11](x#y) [a](https://e.org/#frag)", .tag).isEmpty)
    #expect(texts("[#tag @2026-12-11](x#y)", .date).isEmpty)
    // Emphasis in the label works.
    #expect(texts("[**b**](u)", .strong) == ["**b**"])
}

@Test func urls() {
    #expect(
        texts("see https://e.com/a#sec, and www.example.org/x#y.", .url) == [
            "https://e.com/a#sec", "www.example.org/x#y",
        ])
    #expect(
        texts("<https://e.com/#c> <a@b.cz> (https://e.com/a_b_c)", .url) == [
            "<https://e.com/#c>", "<a@b.cz>", "https://e.com/a_b_c",
        ])
    #expect(texts("https://e.com/a#sec", .tag).isEmpty)
    #expect(texts("https://en.wikipedia.org/wiki/A_(b)", .url) == ["https://en.wikipedia.org/wiki/A_(b)"])
}

@Test func tags() {
    let text = "#kolo #servis-kola #servis_kola #q4 #oblast/dilna/naradi #údržba #Zahrada #face #konec. #a,b (#x) (#y"
    #expect(
        texts(text, .tag) == [
            "#kolo", "#servis-kola", "#servis_kola", "#q4", "#oblast/dilna/naradi", "#údržba", "#Zahrada", "#face",
            "#konec", "#a",
        ])
    // Not tags: starts with a digit, a hex color, in a word, with a colon, escaped, `#` alone.
    #expect(texts("#2026 #1abc # a #ff0000 #1f6feb #12345678 C# a#b #st: \\#no", .tag).isEmpty)
    #expect(texts("#abcd #1234 #fff #ABC #1f6feb #FFFF", .tag) == ["#abcd", "#fff", "#ABC", "#FFFF"])
    // Decomposed accents are part of the tag (e + U+0301), non-BMP letters too.
    let decomposed = "#caf\u{65}\u{301} #\u{1D4D0}b"
    #expect(texts(decomposed, .tag).count == 2)
    #expect(texts("#tag\u{301}", .tag) == ["#tag\u{301}"])
    #expect(texts("x#tag", .tag).isEmpty)
}

@Test func dates() {
    #expect(
        texts("@2026-12-11 and @2026-12-11 09:30, @2026-12-11 9:30. @2024-02-29", .date)
            == ["@2026-12-11", "@2026-12-11 09:30", "@2026-12-11 9:30", "@2024-02-29"])
    // Not valid: not a date, glued to text, two spaces before the time, bad time.
    #expect(texts("@2026-02-30 @2026-13-01 @2025-02-29 @2026-12-11x @petrovi mail@2026-12-11 @26-12-11", .date).isEmpty)
    #expect(texts("@2026-12-11  09:30", .date) == ["@2026-12-11"])
    #expect(texts("@2026-12-11 24:00 @2026-12-12 9:5", .date) == ["@2026-12-11", "@2026-12-12"])
    #expect(texts("(@2026-12-11) \\@2026-12-11", .date).isEmpty)
    // The first date counts in a task, every date is a token elsewhere.
    #expect(texts("- [ ] a @2026-12-11 b @2026-12-12", .date) == ["@2026-12-11"])
    #expect(texts("a @2026-12-11 b @2026-12-12", .date).count == 2)
}

@Test func badges() {
    #expect(
        texts("[a]{.badge .green} [b]{.badge} [c]{.green .badge} [d]{.other} [e]{.badge .pink}", .badge)
            == ["[a]{.badge .green}", "[b]{.badge}", "[c]{.green .badge}", "[e]{.badge .pink}"])
    #expect(texts("[a]{.badge .green}", .badgeAttributes) == ["{.badge .green}"])
    #expect(texts("\\[a]{.badge} `[b]{.badge}`", .badge).isEmpty)
    #expect(texts("[a] {.badge}", .badge).isEmpty)
    #expect(texts("## Stav [hotovo]{.badge .green}", .badge) == ["[hotovo]{.badge .green}"])
}

@Test func math() {
    #expect(texts("$x^2$ and $\\frac{a}{b}$", .math) == ["$x^2$", "$\\frac{a}{b}$"])
    #expect(texts("5 $ a 7 $ and $5 and $6", .math).isEmpty)
    #expect(texts("$a*b*c$", .emphasis).isEmpty)
}

@Test func unicodeOffsetsAreUTF16() {
    let note = "😀 #tag 𝒜 **b** é"
    let tokens = MarkdownTokenizer(note).tokens
    let units = Array(note.utf16)
    let tag = tokens.first { $0.kind == .tag }
    #expect(tag?.range == 3..<7)
    #expect(String(decoding: units[tag!.range], as: UTF16.self) == "#tag")
    let strong = tokens.first { $0.kind == .strong }
    #expect(String(decoding: units[strong!.range], as: UTF16.self) == "**b**")
    #expect(strong?.nsRange.location == strong?.range.lowerBound)
}

@Test func neverCrashesOnOddInput() {
    let odd = [
        "", "\u{0}", "\r", "\n\r", ">", ">>>", "- ", "-\t", "[", "[[", "]]", "![", "![[", "`", "``", "%%", "%", "|",
        "||",
        "| - |", "***", "~~~", "$", "$$", "<", "<!--", "\\", "\\\\", "#", "@", "^", "!", "* [ ]", "- [", "1.",
        "999999999999. x",
        "\u{FEFF}", "\u{FEFF}---", "---\n---", "---\n", "...\n", "a\u{0}b", "\u{1F600}\u{301}",
        String(repeating: "[", count: 5000),
        String(repeating: "*a ", count: 5000), String(repeating: "> ", count: 500) + "x",
        String(repeating: "- ", count: 500) + "x",
    ]
    for text in odd { _ = MarkdownTokenizer(text).tokens }
}

@Test func linkDestinationsWithParenthesesAndTitles() {
    #expect(texts("[note](<notes/a(b.md>)", .link) == ["[note](<notes/a(b.md>)"])
    #expect(texts("[note](<notes/a(b.md>)", .linkTarget) == ["notes/a(b.md"])
    #expect(texts("[note](<notes/a)b.md>)", .linkTarget) == ["notes/a)b.md"])
    #expect(texts("[note](a.md \"Review (draft\")", .link) == ["[note](a.md \"Review (draft\")"])
    #expect(texts("[note](a.md 'it''s' )", .link).isEmpty)
    #expect(texts("[note](a.md (title))", .linkTarget) == ["a.md"])
    #expect(texts("![img](<a b.png> \"t\")", .image) == ["![img](<a b.png> \"t\")"])
    #expect(texts("[x]()", .link) == ["[x]()"])
    // A space in a plain destination is not a link (CommonMark).
    #expect(texts("[a](my file.md)", .link).isEmpty)
    #expect(texts("[a](f(1).md) and [b](f\\).md)", .linkTarget) == ["f(1).md", "f\\).md"])
}

@Test func onlyTheSchemesOfThePreviewAreLinks() {
    // The preview (linkify) links `http`, `https`, `ftp` (in any case), `www.` and mailto; other schemes are text.
    #expect(
        texts(
            "ws://a.org wss://b.org webcal://c.org file:///x gopher://g.org www.d.org https://e.org FTP://f.org", .url)
            == ["www.d.org", "https://e.org", "FTP://f.org"])
    #expect(texts("www. www.x", .url) == ["www.x"])
}

@Test func unmatchedBacktickRunsInLinkLabels() {
    // The tail of an unmatched run is not an opener of its own.
    #expect(texts("[a ``](u) `", .link) == ["[a ``](u)"])
    #expect(texts("![a ```](u) ``", .image) == ["![a ```](u)"])
    #expect(texts("[a `]` b](u)", .link) == ["[a `]` b](u)"])
    // An escaped backtick opens nothing; the rest of its run does.
    #expect(texts("\\``code`", .inlineCode) == ["`code`"])
}

@Test func manyBacktickRunsStayFast() {
    var line = "x "
    for n in 1...1400 { line += String(repeating: "`", count: n) + " " }
    let clock = ContinuousClock()
    let duration = clock.measure { _ = MarkdownTokenizer(line + "\n").tokens }
    #if !DEBUG
    #expect(duration < .milliseconds(300))
    #endif
    #expect(duration < .seconds(20))
}

@Test func inlineHTMLTagsAndComments() {
    let text = "a <span title=\"x y\">b</span> <!-- c --> <br/> d"
    #expect(texts(text, .inlineHTML) == ["<span title=\"x y\">", "</span>", "<!-- c -->", "<br/>"])
    // not a tag: a comparison, an autolink, code
    #expect(texts("a < b > c <https://example.com> `<b>`", .inlineHTML).isEmpty)
}
