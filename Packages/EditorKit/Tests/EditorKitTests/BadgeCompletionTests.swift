import Foundation
import Testing

@testable import EditorKit

@Suite struct BadgeCompletionTests {
    /// The context for the caret at `‸` in `marked`.
    private func context(_ marked: String) -> LinkCompletionContext? {
        let caret = (marked as NSString).range(of: "‸").location
        let text = marked.replacingOccurrences(of: "‸", with: "") as NSString
        return BadgeCompletion.context(in: text, caret: caret)
    }

    /// The text after the color `color` was accepted at `‸`, with `‸` at the caret.
    private func accepted(_ marked: String, color: BadgeColor = .green) throws -> String {
        let found = try #require(context(marked))
        let text = marked.replacingOccurrences(of: "‸", with: "") as NSString
        let edit = BadgeCommands.complete(color: color, over: found.range)
        let result = NSMutableString(string: text.replacingCharacters(in: edit.range, with: edit.replacement))
        result.insert("‸", at: edit.selection.location)
        return result as String
    }

    @Test func opensBehindTheBrace() throws {
        let found = try #require(context("a [new]{‸"))
        #expect(found.stage == .badge && found.query.isEmpty && found.range == NSRange(location: 8, length: 0))
        for typed in [".", ".b", ".badge", ".badge ", ".badge .", ".bl", ".badge .gr", "zel", ".Zel", ".žlu"] {
            #expect(context("[x]{\(typed)‸")?.query == typed, "\(typed)")
        }
    }

    @Test func completesTheWholeAttributes() throws {
        #expect(try accepted("[x]{‸") == "[x]{.badge .green}‸")
        #expect(try accepted("[x]{.b‸ tail") == "[x]{.badge .green}‸ tail")
        // What is left of the braces behind the caret goes too.
        #expect(try accepted("[x]{.badge .gr‸ee} tail") == "[x]{.badge .green}‸ tail")
        #expect(try accepted("[x]{‸}") == "[x]{.badge .green}‸")
        // Text behind unclosed braces stays.
        #expect(try accepted("[x]{‸word") == "[x]{.badge .green}‸word")
    }

    @Test func staysClosedElsewhere() {
        for marked in [
            "[x]‸", "x{‸", "[x] {‸", "[x]{.badge .green}‸", "[]{‸", "[ ]{‸", "[[note]]{‸", "[a](u){‸", "[a][b]{‸",
            "![a]{‸", "> [!tip]{‸", "- > [!note]{b‸", "\\[a]{‸", "$\\sqrt[3]{‸", "[x]{#id‸", "[x]{.badgex‸",
            "[x]{.badge .green ‸",
            "[x]{.badge‸}", "[x]{.badge .green‸}", "[x]{.badge .gr‸een}", "[x]{‸.other}", "[x]{.badge .gr‸ .wide}",
            "[x]{\n‸",
        ] {
            #expect(context(marked) == nil, "\(marked)")
        }
    }

    @Test func filtersByTheEnglishAndTheCzechName() {
        #expect(BadgeCompletion.colors(matching: "") == BadgeColor.allCases)
        #expect(BadgeCompletion.colors(matching: ".b") == BadgeColor.allCases)
        #expect(BadgeCompletion.colors(matching: ".bl") == [.blue])
        #expect(BadgeCompletion.colors(matching: ".gr") == [.gray, .green])
        #expect(BadgeCompletion.colors(matching: ".badge .gre") == [.green])
        #expect(BadgeCompletion.colors(matching: "Žlu") == [.yellow])
        #expect(BadgeCompletion.colors(matching: ".zel") == [.green])
        #expect(BadgeCompletion.colors(matching: "cerv") == [.red])
        #expect(BadgeCompletion.colors(matching: "zzz").isEmpty)
    }

    @Test func wrapsOnlyASelectionOfOneLineOutsideBrackets() {
        func canWrap(_ text: String, _ part: String) -> Bool {
            BadgeCommands.canWrap(in: text as NSString, selection: (text as NSString).range(of: part))
        }
        #expect(canWrap("a new thing", "new"))
        #expect(canWrap("[a](u) new", "new"))
        #expect(!canWrap("a\nb", "a\nb"))
        #expect(!canWrap("a\r\nb", "a\r\nb"))
        #expect(!canWrap("a [b] c", "a [b]"))
        #expect(!canWrap("[new]{.badge .red}", "new"))
        #expect(!canWrap("[[my note]]", "note"))
        #expect(!canWrap("a  b", "  "))
        #expect(!BadgeCommands.canWrap(in: "ab", selection: NSRange(location: 1, length: 0)))
    }
}
