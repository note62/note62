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
