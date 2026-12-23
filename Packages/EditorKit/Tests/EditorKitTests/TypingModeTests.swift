import Foundation
import Testing

@testable import EditorKit

/// Where the keyboard of iOS may correct and capitalize (#1116). The caret is `‸` in the text.
struct TypingModeTests {
    private func mode(_ marked: String, plainText: Bool = false) -> TypingMode? {
        let caret = (marked as NSString).range(of: "‸")
        let text = (marked as NSString).replacingCharacters(in: caret, with: "")
        return TypingMode.at(
            NSRange(location: caret.location, length: 0), in: text as NSString, syntax: SyntaxModel(text),
            isPlainText: plainText)
    }

    @Test(arguments: [
        "‸",
        "# Porada týmu\n\nDnes jsme probrali rozpočet‸",
        "# Weekly sync\n\nWe agreed on the plan. ‸",
        "## ‸",
        "- Koupit mléko‸",
        "- ‸",
        "- [ ] ‸",
        "- [ ] Zavolat účetní @2026-12-23 a ‸",
        "> [!note] Poznámka\n> Text calloutu‸",
        "| Jméno | Úkol |\n| --- | --- |\n| Eva | napsat zápis‸ |",
        "Text s **tučným slovem‸** uvnitř.",
        "See [the meeting notes‸](notes/meeting.md) for details.",
        "Viz [[Porady/Leden|lednová porada‸]] a dál.",
        "[[Projekt]] pokračuje‸",
        "Run `make build` and then ‸",
        "Štítek #práce a pak ‸",
        "Odkaz https://example.com/a a pak ‸",
        "Cena je $5 za kus a ‸",
        "Zkratka (viz výše) {} hotovo ‸",
        "```\ncode\n```\n‸",
        "---\ntitle: Note\n---\n‸",
        "[note](<notes/a(b.md>) Continue writing ‸",
        "[poznámka](notes/a.md \"(koncept\") a dál ‸",
        "Stálo to 100$ a ‸",
        "Vzorec $a$ platí ‸",
        "Platí a < b a také <3 ‸",
        "A <b>bold</b> word and ‸",
    ])
    func prose(_ text: String) {
        #expect(mode(text) == .prose, "\(text)")
    }

    @Test(arguments: [
        // Code blocks, inline code, frontmatter, math.
        "```swift\nlet value = 1‸\n```",
        "```\n‸",
        "Text\n\n    indented code‸",
        "Spusťte `make bui‸ld` teď.",
        "Type `git sta‸",
        "Type `git status`‸",
        "---\ntitle: Porada‸\n---\nText",
        "---\ntags:\n  - prá‸ce\n---\n",
        "$$\nx = y‸\n$$",
        "Vzorec $a + b‸$ platí.",
        "Formula $\\alpha + \\beta ‸",
        "Vzorec $x‸",
        "Vzorec $‸",
        "Display $$x + ‸",
        "Text <span class=\\\"custom ‸",
        "Konec </spa‸",
        "Poznámka <!-- dopsat ‸",
        // Link targets and URLs.
        "See [notes](notes/mee‸ting.md).",
        "See [notes](notes/mee‸",
        "Viz [[Porady/Le‸den]]",
        "Viz [[Porady/Le‸",
        "![[obrazek‸.png]]",
        "Web: https://example.com/pa‸",
        "Web: www.exam‸",
        "<https://example.com‸>",
        // Tags, dates, attributes, block ids, HTML.
        "Schůzka #prá‸",
        "Meeting #‸",
        "Termín @‸",
        "Termín @2026-12-‸",
        "- [ ] Task @2026-12-23 09:30‸",
        "[hotovo]{.badge .gre‸en}",
        "## Nadpis {#kotva‸",
        "Odstavec ^blok-1‸",
        "Text <span title=\"x‸\">a</span>",
    ])
    func literal(_ text: String) {
        #expect(mode(text) == .literal, "\(text)")
    }

    /// Every construct that holds a target, an address, a name or code, while it is still being typed (and the
    /// same text once the construct is closed or where it only looks like one).
    @Test(arguments: [
        // Inline links and images, reference links and images, wikilinks and embeds.
        ("[notes](meet‸", TypingMode.literal),
        ("![photo](img/ca‸", .literal),
        ("[notes](a_(b) c‸", .literal),
        ("[notes][release candid‸", .literal),
        ("![photo][cover‸", .literal),
        ("[notes][‸", .literal),
        ("[release notes‸", .prose),
        ("[notes][rc] and ‸", .prose),
        ("[notes][] and ‸", .prose),
        ("[[Porady/Le‸", .literal),
        ("![[obraz‸", .literal),
        ("[[Porady|led‸", .prose),
        // Link definitions, footnotes, callout types.
        ("[rc]:‸", .literal),
        ("[rc]: ‸", .literal),
        ("[rc]: notes/meet‸", .literal),
        ("[rc]: notes/a.md \"Release ‸", .prose),
        ("Text[^pozn‸", .literal),
        ("Text[^‸", .literal),
        ("[^1]: Poznámka pod čarou ‸", .prose),
        ("> [!no‸", .literal),
        ("> [!note] Nadpis ‸", .prose),
        // Autolinks, bare addresses, e-mail addresses.
        ("<https://exa‸", .literal),
        ("<mailto:ja‸", .literal),
        ("https://exa‸", .literal),
        ("www.exa‸", .literal),
        ("jan@exam‸", .literal),
        // Code spans, math, HTML, attributes.
        ("`npm ru‸", .literal),
        ("``a ` b‸", .literal),
        ("`a` and ‸", .prose),
        ("$\\frac‸", .literal),
        ("$$ \\sum‸", .literal),
        ("$$x$$ and ‸", .prose),
        ("<span cla‸", .literal),
        ("<!-- todo ‸", .literal),
        ("[x]{.bad‸", .literal),
        ("${to‸", .literal),
        // Tags, dates, block ids.
        ("#prac‸", .literal),
        ("@2026-1‸", .literal),
        ("Odstavec ^‸", .literal),
    ])
    func unfinished(_ text: String, _ expected: TypingMode) {
        #expect(mode(text) == expected, "\(text)")
    }

    /// A block that is not closed yet has no token; what follows its opening line is still typed into it.
    @Test(arguments: [
        ("$$\n\\alpha + \\beta ‸", TypingMode.literal),
        ("Text\n\n$$\nx = 1\ny = ‸", .literal),
        ("> $$\n> x + ‸", .literal),
        ("---\ntitle: custom ‸", .literal),
        ("---\ntitle: Porada\nauthor: ‸", .literal),
        ("---\n‸", .literal),
        ("$$\nx\n$$\nA dál ‸", .prose),
        ("$$\nx = 1\n\nDalší odstavec ‸", .prose),
        ("$$x$$\nText ‸", .prose),
        ("---\ntitle: Porada\n---\nText ‸", .prose),
        ("---\n\nText za čarou ‸", .prose),
        ("Text\n\n---\nPod čarou ‸", .prose),
    ])
    func unfinishedBlock(_ text: String, _ expected: TypingMode) {
        #expect(mode(text) == expected, "\(text)")
    }

    /// The quote or the list item of an open `$$` ends it.
    @Test(arguments: [
        ("> $$\n> x\n# Ordinary heading\nContinue writing ‸", TypingMode.prose),
        ("> $$\n> x\nText ‸", .prose),
        ("> $$\n‸", .prose),
        ("> > $$\n> x ‸", .prose),
        ("- $$\n  x\n- another item ‸", .prose),
        ("- item\n  $$\n  x\nProse ‸", .prose),
        ("> $$\n> x\n> y ‸", .literal),
        ("- $$\n  x + ‸", .literal),
        ("- item\n  $$\n  x ‸", .literal),
        ("$$\n> x ‸", .literal),
    ])
    func openBlockInContainer(_ text: String, _ expected: TypingMode) {
        #expect(mode(text) == expected, "\(text)")
    }

    /// The `\|` of a wikilink in a table separates the alias as `|` does.
    @Test(arguments: [
        "[[Note\\|display na‸me]]",
        "| Odkaz |\n| --- |\n| [[Porady\\|lednová po‸rada]] |",
        "[[Note\\|display ‸",
    ])
    func escapedAliasSeparator(_ text: String) {
        #expect(mode(text) == .prose, "\(text)")
    }

    /// A `>` in a quoted attribute or in a comment does not end it.
    @Test(arguments: [
        ("Text <span title=\"a > custom ‸", TypingMode.literal),
        ("Text <span title='a > custom ‸", .literal),
        ("<a title = \"x>y\" hre‸", .literal),
        ("<!-- a > b ‸", .literal),
        ("<span title=\"a > b\"> and ‸", .prose),
        ("<span title=\"it's\" > and ‸", .prose),
        ("<!-- it's > done --> and ‸", .prose),
        ("<b>it's \"fine\" ‸", .prose),
    ])
    func quotedInHTML(_ text: String, _ expected: TypingMode) {
        #expect(mode(text) == expected, "\(text)")
    }

    @Test func plainTextFileIsLiteral() {
        #expect(mode("flowchart LR\n  a --> b‸", plainText: true) == .literal)
    }

    @Test func selectionCountsFromItsStart() {
        let text = "Run `make` now"
        let range = NSRange(location: 6, length: 6)
        #expect(TypingMode.at(range, in: text as NSString, syntax: SyntaxModel(text), isPlainText: false) == .literal)
    }

    @Test func unsettledTokensGiveNoAnswer() {
        var syntax = SyntaxModel(String(repeating: "řádek\n", count: 100))
        syntax.replace(0..<0, with: "```\n", budget: 1)
        #expect(syntax.needsRecompute)
        let text = "```\n" + String(repeating: "řádek\n", count: 100)
        let range = NSRange(location: 200, length: 0)
        #expect(TypingMode.at(range, in: text as NSString, syntax: syntax, isPlainText: false) == nil)
    }
}
