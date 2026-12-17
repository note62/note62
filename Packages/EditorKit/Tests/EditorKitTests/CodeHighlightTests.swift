#if canImport(AppKit)
import AppKit
import Foundation
import Testing
import ThemeKit

@testable import EditorKit

/// The code blocks of the languages of `CodeLanguage` in the editor (docs/03).
@MainActor @Suite struct CodeHighlightTests {
    private func color(_ storage: NSTextStorage, _ needle: String, after: String = "") -> NSColor? {
        let string = storage.string as NSString
        let start = after.isEmpty ? 0 : string.range(of: after).location
        let range = string.range(of: needle, range: NSRange(location: start, length: string.length - start))
        return storage.attribute(.foregroundColor, at: range.location, effectiveRange: nil) as? NSColor
    }

    private func expected(_ role: ColorRole) -> NSColor? { makeStyle().color(role) }

    private let script = "```js\nconst a = \"s\"; // c\n/* open\nstill */ let b = 42\n```\n\ntext\n"

    @Test func aCodeBlockGetsTheColorsOfTheTokens() {
        let (storage, _) = makeHighlighted(script)
        #expect(color(storage, "const") == expected(.syntaxKeyword))
        #expect(color(storage, "\"s\"") == expected(.syntaxString))
        #expect(color(storage, "// c") == expected(.syntaxComment))
        #expect(color(storage, "still") == expected(.syntaxComment))
        #expect(color(storage, "42") == expected(.syntaxNumber))
        #expect(color(storage, "text") != expected(.syntaxCode))
    }

    @Test func anUnknownLanguageStaysOneColor() {
        let (storage, _) = makeHighlighted("```cobol\nlet a = 1\n```\n")
        #expect(color(storage, "let") == expected(.syntaxCode))
    }

    @Test func theLinesStayCodeForTheCommandsOfTheEditor() {
        let (_, controller) = makeHighlighted(script)
        let string = controller.storage.string as NSString
        #expect(controller.lineKind(at: string.range(of: "const").location) == .code)
        #expect(controller.lineKind(at: string.range(of: "still").location) == .code)
    }

    @Test func aBlockWithoutClosingFenceAndAnEmptyBlockAreHandled() {
        let (open, _) = makeHighlighted("```yaml\nkey: 1\n")
        #expect(color(open, "key") == expected(.syntaxKeyword))
        let (empty, _) = makeHighlighted("```py\n```\n\ntext\n")
        #expect(color(empty, "text") != expected(.syntaxCode))
    }

    @Test func aBlockInAQuoteIsHighlightedWithoutTheMarker() {
        let (storage, _) = makeHighlighted("> ```json\n> {\"a\": 1}\n> ```\n")
        #expect(color(storage, "\"a\"") == expected(.syntaxKeyword))
        #expect(color(storage, "1") == expected(.syntaxNumber))
    }

    @Test func anEditEqualsAFreshStyle() {
        let edits: [(String, String)] = [
            ("```js\nlet a = 1\n/* x\ny */\nlet b = `t\nu`\n```\n", "let a"),
            ("```py\nx = 1\ns = \"\"\"a\nb\"\"\"\ny = 2\n```\n", "x = 1"),
            ("```sh\necho \"$A\"\nif x; then y; fi\n```\n", "echo"),
        ]
        for (text, marker) in edits {
            let (storage, _) = makeHighlighted(text)
            let spot = (storage.string as NSString).range(of: marker)
            for insertion in ["/*", "\"\"\"", "`", "\""] {
                storage.replaceCharacters(in: NSRange(location: spot.location, length: 0), with: insertion)
                #expect(firstDifference(storage, makeHighlighted(storage.string).0) == nil)
                storage.replaceCharacters(in: NSRange(location: spot.location, length: insertion.utf16.count), with: "")
                #expect(firstDifference(storage, makeHighlighted(storage.string).0) == nil)
            }
        }
    }

    @Test func editingTheFenceLanguageStylesTheWholeBlockAgain() {
        let (storage, _) = makeHighlighted(script)
        storage.replaceCharacters(in: NSRange(location: 3, length: 2), with: "text")
        #expect(color(storage, "const") == expected(.syntaxCode))
        storage.replaceCharacters(in: NSRange(location: 3, length: 4), with: "js")
        #expect(color(storage, "const") == expected(.syntaxKeyword))
    }

    @Test func aBigBlockIsStyledInTime() {
        var text = "```ts\n"
        for index in 0..<500 { text += "const k\(index) = { a: [1, 2.5, \"s\"], b: `t` }; // c\n" }
        text += "```\n"
        let clock = ContinuousClock()
        let loaded = clock.measure {
            let (storage, _) = makeHighlighted(text)
            #expect(color(storage, "// c", after: "k499") == expected(.syntaxComment))
        }
        #expect(loaded < .seconds(10))
        let (storage, controller) = makeHighlighted(text)
        let edited = clock.measure {
            storage.replaceCharacters(in: NSRange(location: 20, length: 0), with: "/*")
            controller.styleAllNow()
        }
        #expect(edited < .seconds(5))
    }

    @Test func aBigBlockOfEveryNewLanguageIsStyledInTime() {
        let lines: [String: String] = [
            "swift": "@MainActor func f(i) -> Int { let s = \"a\" // c",
            "sql": "SELECT a, count(*) FROM t WHERE x = 's' AND y > 10 -- c",
            "html": "<a href=\"x\" data-id='1'>text</a><!-- c -->",
            "css": "a:hover { color: #fff; margin: -1.5em 50% } /* c */",
            "go": "func f() { s := `raw` + \"a\" } // c",
            "rust": "fn f<'a>(x: &'a str) -> u32 { 5u32 } // c",
            "java": "@Override public void f() { long n = 10L; } // c",
            "kotlin": "fun f() = when (x) { 1 -> \"a\" else -> null } // c",
            "c": "#include <stdio.h> int main() { return 0x10u; } // c",
        ]
        let clock = ContinuousClock()
        for (language, line) in lines {
            var text = "```\(language)\n"
            for _ in 0..<500 { text += line + "\n" }
            text += "```\n"
            let loaded = clock.measure {
                let (storage, _) = makeHighlighted(text)
                #expect(storage.length == text.utf16.count)
            }
            #expect(loaded < .seconds(10), "\(language)")
            let (storage, controller) = makeHighlighted(text)
            let edited = clock.measure {
                storage.replaceCharacters(in: NSRange(location: 20, length: 0), with: "/*")
                controller.styleAllNow()
            }
            #expect(edited < .seconds(5), "\(language)")
        }
    }
}
#endif
