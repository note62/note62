#if canImport(AppKit)
import AppKit
import Foundation
import MarkdownKit
import Testing
import ThemeKit

@testable import EditorKit

/// KaTeX formulas and `markmap` blocks in the editor (docs/03).
@MainActor @Suite struct MathMarkmapHighlightTests {
    private func color(_ storage: NSTextStorage, _ needle: String, after: String = "") -> NSColor? {
        let string = storage.string as NSString
        let start = after.isEmpty ? 0 : string.range(of: after).location
        let range = string.range(of: needle, range: NSRange(location: start, length: string.length - start))
        return storage.attribute(.foregroundColor, at: range.location, effectiveRange: nil) as? NSColor
    }

    private func expected(_ role: ColorRole) -> NSColor? { makeStyle().color(role) }

    private func scan(_ text: String) -> [(DiagramTokenKind, String)] {
        let units = Array(text.utf16)
        return MathLineScanner.scan(units).map { token in
            (token.kind, String(decoding: units[token.range], as: UTF16.self))
        }
    }

    // MARK: Scanner

    @Test func theScannerTellsCommandsBracesScriptsAndNumbers() {
        let tokens = scan("$\\frac{a_1}{b^2}$")
        #expect(tokens.map(\.1) == ["\\frac", "{", "_", "1", "}", "{", "^", "2", "}"])
        #expect(
            tokens.map(\.0) == [
                .keyword, .operator, .operator, .number, .operator, .operator, .operator, .number, .operator,
            ])
    }

    @Test func aCommentGoesToTheEndOfTheLineButNotOverTheClosingDollar() {
        let tokens = scan("$x % note$")
        #expect(tokens.map(\.1) == ["% note"])
        #expect(tokens.map(\.0) == [.comment])
    }

    @Test func anEscapedDollarOrPercentIsACommandNotADelimiterOrAComment() {
        let tokens = scan("$a\\$ + 3\\% b$")
        #expect(tokens.map(\.1) == ["\\$", "3", "\\%"])
        #expect(tokens.map(\.0) == [.keyword, .number, .keyword])
    }

    @Test func aDecimalNumberIsOneToken() {
        #expect(scan("$3.14 + 2.$").map(\.1) == ["3.14", "2"])
    }

    @Test func aLoneBackslashAtTheEndAndEmptyInputAreHarmless() {
        #expect(scan("$a\\").map(\.1) == ["\\"])
        #expect(scan("").isEmpty)
        #expect(scan("$$").isEmpty)
    }

    // MARK: Formulas in a note

    private let formulas = """
        Inline $\\alpha^2 + 3$ and money $5 and \\beta

        $$
        \\begin{matrix}
        a & b % pick
        \\end{matrix}
        $$

        - [ ] $\\gamma$ task
        """

    @Test func anInlineFormulaGetsCommandsNumbersAndScripts() {
        let (storage, _) = makeHighlighted(formulas)
        #expect(color(storage, "\\alpha") == expected(.syntaxKeyword))
        #expect(color(storage, "^") == expected(.syntaxOperator))
        #expect(color(storage, "3", after: "alpha") == expected(.syntaxNumber))
        #expect(color(storage, "+", after: "alpha") == expected(.syntaxMath))
    }

    @Test func anUnclosedDollarIsNotAFormula() {
        let (storage, _) = makeHighlighted(formulas)
        #expect(color(storage, "\\beta") != expected(.syntaxKeyword))
    }

    @Test func aDisplayFormulaIsScannedLineByLine() {
        let (storage, _) = makeHighlighted(formulas)
        #expect(color(storage, "\\begin") == expected(.syntaxKeyword))
        #expect(color(storage, "&") == expected(.syntaxOperator))
        #expect(color(storage, "% pick") == expected(.syntaxComment))
        #expect(color(storage, "\\end") == expected(.syntaxKeyword))
    }

    @Test func aFormulaInATaskStillGetsItsColors() {
        let (storage, _) = makeHighlighted(formulas)
        #expect(color(storage, "\\gamma") == expected(.syntaxKeyword))
    }

    @Test func aFormulaInAHeadingOrEmphasisKeepsTheSizeAndTheTraits() {
        let (storage, _) = makeHighlighted("# Head $x + \\alpha$\n\n*see $\\beta$ here*\n")
        let string = storage.string as NSString
        func font(_ needle: String) -> NSFont? {
            storage.attribute(.font, at: string.range(of: needle).location, effectiveRange: nil) as? NSFont
        }
        #expect(font("\\alpha")?.pointSize == font("Head")?.pointSize)
        #expect(font("\\alpha")?.pointSize != font("here")?.pointSize)
        let italic = font("\\beta")?.fontDescriptor.symbolicTraits.contains(.italic)
        #expect(italic == true)
        #expect(color(storage, "\\alpha") == expected(.syntaxKeyword))
    }

    @Test func theLinesOfAFormulaStayMathForTheCommands() {
        let (_, controller) = makeHighlighted("$$\n- [ ] \\frac{1}{2}\n$$\n")
        let second = (controller.storage.string as NSString).range(of: "- [ ]").location
        #expect(controller.lineKind(at: second) == .code)
    }

    @Test func anEditInAFormulaStylesItAgain() {
        let (storage, _) = makeHighlighted("a $x$ b\n")
        storage.replaceCharacters(in: NSRange(location: 3, length: 1), with: "\\pi")
        #expect(color(storage, "\\pi") == expected(.syntaxKeyword))
        #expect(firstDifference(storage, makeHighlighted(storage.string).0) == nil)
    }

    // MARK: Markmap

    private let map = """
        ```markmap
        ---
        markmap:
          colorFreezeLevel: 2
        ---
        # Root
        - [site](https://example.com) and **bold**
          - child *soft*
        ```
        """

    @Test func theContentOfAMarkmapBlockIsMarkdown() {
        let (storage, _) = makeHighlighted(map)
        #expect(color(storage, "colorFreezeLevel") == expected(.syntaxFrontmatter))
        #expect(color(storage, "markmap:", after: "---") == expected(.syntaxFrontmatterKey))
        #expect(color(storage, "# ") == expected(.syntaxMarker))
        #expect(color(storage, "Root") == expected(.text))
        #expect(color(storage, "- ", after: "Root") == expected(.syntaxMarker))
        #expect(color(storage, "site") == expected(.syntaxLink))
        #expect(color(storage, "bold") == expected(.syntaxStrong))
        #expect(color(storage, "soft") == expected(.syntaxEmphasis))
        #expect(color(storage, "```markmap") == expected(.syntaxMarker))
    }

    @Test func aMarkmapHeadingKeepsTheSizeOfTheCode() {
        let (storage, _) = makeHighlighted(map)
        let string = storage.string as NSString
        let root = string.range(of: "Root")
        let code = string.range(of: "child")
        let heading = storage.attribute(.font, at: root.location, effectiveRange: nil) as? NSFont
        let body = storage.attribute(.font, at: code.location, effectiveRange: nil) as? NSFont
        #expect(heading?.pointSize == body?.pointSize)
    }

    @Test func theLinesOfAMarkmapBlockStayCode() {
        let (_, controller) = makeHighlighted(map)
        let string = controller.storage.string as NSString
        #expect(controller.lineKind(at: string.range(of: "- child").location) == .code)
        #expect(controller.lineKind(at: string.range(of: "# Root").location) == .code)
    }

    @Test func anEmptyMarkmapBlockAndOneWithoutClosingFenceAreHandled() {
        let (empty, _) = makeHighlighted("```markmap\n```\n\ntext\n")
        #expect(color(empty, "text") != expected(.syntaxCode))
        let (open, _) = makeHighlighted("intro\n\n```markmap\n# Root\n- **item**\n")
        #expect(color(open, "item") == expected(.syntaxStrong))
        #expect(color(open, "# ") == expected(.syntaxMarker))
    }

    @Test func aMarkmapBlockInAQuoteIsHighlightedWithoutTheMarker() {
        let (storage, _) = makeHighlighted("> ```markmap\n> # Root\n> - **item**\n> ```\n")
        #expect(color(storage, "item") == expected(.syntaxStrong))
        #expect(color(storage, "# ") == expected(.syntaxMarker))
    }

    @Test func editingTheFenceLanguageStylesTheWholeBlockAgain() {
        let (storage, _) = makeHighlighted(map)
        storage.replaceCharacters(in: NSRange(location: 3, length: 7), with: "text")
        #expect(color(storage, "bold") == expected(.syntaxCode))
        #expect(firstDifference(storage, makeHighlighted(storage.string).0) == nil)
        storage.replaceCharacters(in: NSRange(location: 3, length: 4), with: "markmap")
        #expect(color(storage, "bold") == expected(.syntaxStrong))
    }

    @Test func anEditInsideTheBlockEqualsAFreshStyle() {
        // Closing and opening the frontmatter, a setext underline, a blank line inside the list.
        let edits: [(String, String)] = [
            ("```markmap\n---\nmarkmap:\n  a: 1\n# Root\n```\n", "# Root"),
            ("```markmap\n---\nmarkmap:\n  a: 1\n---\n# Root\n```\n", "# Root"),
            ("```markmap\nTitle\n- item\n```\n", "- item"),
            ("```markmap\n- one\n\n- two **x**\n  - deep\n```\n", "- two"),
        ]
        for (text, marker) in edits {
            let (storage, _) = makeHighlighted(text)
            let spot = (storage.string as NSString).range(of: marker)
            storage.replaceCharacters(in: NSRange(location: spot.location + spot.length - 1, length: 1), with: "=")
            #expect(firstDifference(storage, makeHighlighted(storage.string).0) == nil)
            storage.replaceCharacters(in: NSRange(location: spot.location, length: 0), with: "---\n")
            #expect(firstDifference(storage, makeHighlighted(storage.string).0) == nil)
        }
    }

    @Test func anEditOutsideTheBlockDoesNotScanItAgainAndAFormulaStylesOnlyItsLine() {
        let (storage, controller) = makeHighlighted("```markmap\n# Root\n```\n\nA $x$ b\n")
        #expect(controller.diagramBlockScans == 1)
        storage.replaceCharacters(
            in: NSRange(location: (storage.string as NSString).range(of: "x").location, length: 1), with: "\\pi")
        #expect(controller.diagramBlockScans == 1)
        #expect(controller.styledEnd == storage.length)
        #expect(color(storage, "\\pi") == expected(.syntaxKeyword))
    }

    // MARK: Performance

    @Test func aBigMarkmapBlockAndFormulasAreStyledInTime() {
        var text = "```markmap\n"
        for index in 0..<400 { text += "- item **\(index)** [link](https://example.com/\(index))\n" }
        text += "```\n\n"
        for index in 0..<300 { text += "Formula $\\frac{a_\(index)}{b^2} + 3.5$ % c\n" }
        let clock = ContinuousClock()
        let loaded = clock.measure {
            let (storage, _) = makeHighlighted(text)
            #expect(color(storage, "link", after: "item **399") == expected(.syntaxLink))
        }
        #expect(loaded < .seconds(10))
        let (storage, controller) = makeHighlighted(text)
        controller.recordsTimings = true
        let edited = clock.measure {
            storage.replaceCharacters(in: NSRange(location: 20, length: 0), with: "x")
            controller.styleAllNow()
        }
        #expect(edited < .seconds(5))
    }
}
#endif
