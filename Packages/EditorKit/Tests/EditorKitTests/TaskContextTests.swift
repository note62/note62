import Foundation
import MarkdownKit
import Testing

@testable import EditorKit

/// The task button in every context: the result has a checkbox on each changed line and the other lines are read
/// as before, or there is no edit.
@Suite struct TaskContextTests {
    private func plain(_ marked: String) -> String {
        marked.replacingOccurrences(of: "‸", with: "").replacingOccurrences(of: "‹", with: "")
            .replacingOccurrences(of: "›", with: "")
    }

    private func checkboxes(_ text: String) -> Int {
        MarkdownTokenizer(text).tokens.filter {
            if case .taskCheckbox = $0.kind { return true }
            return false
        }.count
    }

    private func codeLines(_ text: String) -> [String] {
        let nsText = text as NSString
        var starts: [Int] = []
        var location = 0
        while location < nsText.length {
            starts.append(location)
            location = NSMaxRange(nsText.lineRange(for: NSRange(location: location, length: 0)))
        }
        let lines = text.components(separatedBy: .newlines)
        let tokens = MarkdownTokenizer(text).tokens.filter { $0.kind == .codeBlock || $0.kind == .indentedCode }
        return tokens.compactMap { token in starts.lastIndex { $0 <= token.range.lowerBound }.map { lines[$0] } }
    }

    private static let contexts: [(String, Bool)] = {
        var table: [(String, Bool)] = []
        for spaces in 0...8 {
            table.append(("para\n\n" + String(repeating: " ", count: spaces) + "‸\n\ntail", true))
            table.append(("text\n" + String(repeating: " ", count: spaces) + "more‸\n\ntail", true))
        }
        table += [
            ("para\n\n\t‸\n\ntail", true), ("para\n\n \t‸\n\ntail", true), ("text\n\tmore‸\n\ntail", true),
            ("- a\n\n    ‸\n\ntail", true), ("- a\n    cont‸\n\ntail", true), ("1. a\n     cont‸\n\ntail", true),
            ("> ‸\n\ntail", true), ("> a‸\n\ntail", true), ("> a\n>     ‸\n\ntail", true), ("- > a‸\n\ntail", true),
            ("    code‸\n\ntail", true), ("‹one\n    two›\n\ntail", true), ("‹> a\n>     b›\n\ntail", true),
            ("text\r\n    more‸\r\n\r\ntail", true), ("para\r\n\r\n    ‸\r\n\r\ntail", true),
            // The underline of a heading would take the heading of the line above with it.
            ("Title\n‸===\n\ntail", false), ("Title\n‸---\n\ntail", false), ("‸Title\n===\n\ntail", true),
            // In a comment or a math block a marker is text, no task: no edit.
            ("%%\nc‸\n%%\n\ntail", false), ("$$\nx‸\n$$\n\ntail", false),
        ]
        return table
    }()

    @Test(arguments: contexts)
    func makesATaskOrNothing(marked: String, expectsTask: Bool) {
        guard let result = run(.insertTask, marked) else {
            #expect(!expectsTask, "no edit for \(marked.debugDescription)")
            return
        }
        #expect(expectsTask, "an edit for \(marked.debugDescription)")
        let before = plain(marked)
        let after = plain(result)
        let added = marked.contains("‹") ? 2 : 1
        #expect(checkboxes(after) >= checkboxes(before) + 1, "no checkbox in \(after.debugDescription)")
        #expect(checkboxes(after) <= checkboxes(before) + added, "too many in \(after.debugDescription)")
        // Nothing that was no code is code now (the line with the task is the one that was edited).
        let newCode = codeLines(after).filter { !codeLines(before).contains($0) }
        #expect(newCode.isEmpty, "code lines \(newCode) in \(after.debugDescription)")
        if let tail = after.components(separatedBy: .newlines).firstIndex(of: "tail") {
            let lines = after.components(separatedBy: .newlines)
            #expect(!codeLines(after).contains(lines[tail]), "tail is code in \(after.debugDescription)")
        }
    }

    @Test func aBlankLineOfFourSpacesGetsThreeAndAMarker() {
        #expect(run(.insertTask, "para\n\n    ‸\n\ntail") == "para\n\n   - [ ] ‸\n\ntail")
        #expect(run(.insertTask, "para\n\n\t‸\n\ntail") == "para\n\n   - [ ] ‸\n\ntail")
    }

    @Test func aContinuationInAnItemStaysInTheItem() {
        #expect(run(.insertTask, "- a\n    cont‸") == "- a\n    - [ ] cont‸")
    }
}
