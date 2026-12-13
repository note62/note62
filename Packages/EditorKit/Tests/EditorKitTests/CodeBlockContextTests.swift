import Foundation
import MarkdownKit
import Testing

@testable import EditorKit

/// The code block button in every context: the result is read by `MarkdownKit` as one closed block that holds
/// the selection (or the empty line at the caret) and leaves the other lines as they were, or there is no edit.
@Suite struct CodeBlockContextTests {
    private struct Reading {
        var text: String
        var fences: Int
        var codeLines: [Int]
        var lines: [String]
    }

    /// The reading of a text by the tokenizer, with its own count of lines (not the one of the command).
    private func read(_ text: String) -> Reading {
        let nsText = text as NSString
        var starts: [Int] = []
        var location = 0
        while location < nsText.length {
            starts.append(location)
            location = NSMaxRange(nsText.lineRange(for: NSRange(location: location, length: 0)))
        }
        func line(of offset: Int) -> Int { starts.lastIndex { $0 <= offset } ?? 0 }
        let tokens = MarkdownTokenizer(text).tokens
        let codeLines = Set(tokens.filter { $0.kind == .codeBlock }.map { line(of: $0.range.lowerBound) })
        return Reading(
            text: text, fences: tokens.filter { $0.kind == .codeFence }.count, codeLines: codeLines.sorted(),
            lines: text.components(separatedBy: .newlines))
    }

    private func plain(_ marked: String) -> String {
        marked.replacingOccurrences(of: "‸", with: "").replacingOccurrences(of: "‹", with: "")
            .replacingOccurrences(of: "›", with: "")
    }

    /// A context and what is expected: the block is made (`true`) or there is no edit.
    private static let contexts: [(String, Bool)] = {
        var table: [(String, Bool)] = []
        // A blank line of any indent (spaces and a tab) between paragraphs.
        for spaces in 0...8 {
            table.append(("para\n\n" + String(repeating: " ", count: spaces) + "‸\n\ntail", true))
        }
        table.append(("para\n\n\t‸\n\ntail", true))
        table.append(("para\n\n \t‸\n\ntail", true))
        // A paragraph and its indented continuation.
        for spaces in 0...6 {
            table.append(("text\n" + String(repeating: " ", count: spaces) + "more‸\n\ntail", true))
            table.append(("text\n" + String(repeating: " ", count: spaces) + "‸more\n\ntail", true))
        }
        table.append(("text\n\tmore‸\n\ntail", true))
        // List items, nested, and their content indented by 2 to 5 columns.
        table += [
            ("- a‸\n\ntail", true), ("* a‸\n\ntail", true), ("1. a‸\n\ntail", true), ("10. a‸\n\ntail", true),
            ("- [ ] a‸\n\ntail", true), ("- a\n  - b‸\n\ntail", true), ("1. a\n   1. b‸\n\ntail", true),
            ("- a\n\n  ‸\n\ntail", true), ("1. a\n\n   ‸\n\ntail", true),
        ]
        for columns in 2...5 {
            let pad = String(repeating: " ", count: columns)
            table.append(("- a\n\(pad)cont‸\n\ntail", true))
            table.append(("1. a\n\(pad)cont‸\n\ntail", true))
            table.append(("-   a\n\(pad)cont‸\n\ntail", true))
            table.append(("- a\n\n\(pad)‸\n\ntail", true))
            table.append(("‹- a\n\(pad)cont›\n\ntail", true))
        }
        // Quotes, a quote in an item, an item in a quote.
        table += [
            ("> a‸\n\ntail", true), ("> > a‸\n\ntail", true), ("> ‸\n\ntail", true), (">‸\n\ntail", true),
            ("> - a‸\n\ntail", true), ("> - a\n>   cont‸\n\ntail", true), ("- > a‸\n\ntail", true),
            ("- > a\n  > b‸\n\ntail", true), ("> a\n>     ‸\n\ntail", true), ("> a\n>\n>     ‸\n\ntail", true),
            ("  > a‸\n\ntail", true), ("‹> a\n> b›\n\ntail", true), ("‹> a\n> > b›\n\ntail", true),
        ]
        // A selection across the edge of a container.
        table += [
            ("‹> a\nb›\n\ntail", true), ("‹a\n> b›\n\ntail", true), ("‹- a\nb›\n\ntail", true),
            ("‹- a\n- b›\n\ntail", true), ("‹a\n- b›\n\ntail", true), ("‹> a\n\nb›\n\ntail", true),
            ("‹- a\n\n  b›\n\ntail", true), ("‹1. a\n   b\n2. c›\n\ntail", true),
            ("> ‹a\n> b›\n\ntail", true),
        ]
        // A selection with a fence in it, before and after a block of code. A selection that cuts a block of code
        // (an opening fence without its closing one) would change how the text after it is read: no edit.
        table += [
            ("‹```\ncode\n```›\n\ntail", true), ("```\nx\n```\n‸\n\ntail", true),
            ("```\nx\n```\n\ntext‸\n\ntail", true), ("‹a\n```\nb›\n\ntail", false),
        ]
        // A selection that halves a block construct of the tokenizer (an opening delimiter without the closing one)
        // would change how the lines after it are read (a comment becomes text): no edit. A whole construct is fine.
        table += [
            ("‹intro\n%%›\nsecret\n%%\ntail", false), ("‹intro\n$$›\nx\n$$\ntail", false),
            ("‹---›\ntitle: x\n---\ntail", false), ("‹title: x\n---›\ntail", true),
            ("‹a\n> [!note]›\n> body\n\ntail", false), ("‹a\n| h |\n|---|›\n| c |\n\ntail", false),
            ("‹%%\nc\n%%›\n\ntail", true), ("‹$$\nx\n$$›\n\ntail", true), ("‹> [!note]\n> body›\n\ntail", true),
            ("‹| h |\n|---|\n| c |›\n\ntail", true), ("‹%% one line %%›\n\ntail", true),
            ("%%\nc\n‸\n%%\ntail", false), ("$$\nx‸\n$$\n\ntail", false),
            ("‹a\n%%\nb›\n%%\ntail", false), ("‹a %% b›\nc %%\ntail", false),
        ]
        // The caret on the underline of a heading would take the heading of the line above with the block.
        table += [("Title\n‸===\n\ntail", false), ("Title\n‸---\n\ntail", false), ("‸Title\n===\n\ntail", true)]
        // The caret inside the line, a line at the start of the note, and an empty note.
        table += [("ab‸cd\n\ntail", true), ("‸ab\n\ntail", true), ("‸", true), ("tail\n‸", true)]
        // Windows line ends.
        table += [
            ("text\r\n    more‸\r\n\r\ntail", true), ("- a\r\n  cont‸\r\n\r\ntail", true),
            ("‹> a\r\nb›\r\n\r\ntail", true), ("‹x\r\ny›\r\n\r\ntail", true), ("> a‸\r\n\r\ntail", true),
            ("para\r\n\r\n    ‸\r\n\r\ntail", true),
        ]
        return table
    }()

    @Test(arguments: contexts)
    func makesOneClosedBlock(marked: String, expectsBlock: Bool) throws {
        guard let result = run(.insertCodeBlock, marked) else {
            #expect(!expectsBlock, "no edit for \(marked.debugDescription)")
            return
        }
        #expect(expectsBlock, "an edit for \(marked.debugDescription)")
        let before = read(plain(marked))
        let after = read(plain(result))
        // Two fences more than before, except that the fences of the selection become text.
        let inside = marked.contains("‹") && before.fences > 0
        if inside {
            #expect(after.fences == 2, "\(result.debugDescription)")
        } else {
            #expect(after.fences == before.fences + 2, "\(result.debugDescription)")
        }
        // The text after the block is read as it was: not code.
        let tail = after.lines.firstIndex(of: "tail")
        if let tail { #expect(!after.codeLines.contains(tail), "tail is code in \(result.debugDescription)") }
        // The block is one run of code lines: opening fence, the lines, closing fence.
        let codeLines = after.codeLines
        let isOneRun = zip(codeLines, codeLines.dropFirst()).allSatisfy { $1 == $0 + 1 }
        if before.codeLines.isEmpty || inside { #expect(isOneRun, "\(result.debugDescription)") }
    }

    @Test(arguments: [LineKind.code, .frontmatter, .table])
    func isNotAvailableInCodeFrontmatterAndTables(kind: LineKind) {
        #expect(run(.insertCodeBlock, "‸", kind: kind) == nil)
    }
}
