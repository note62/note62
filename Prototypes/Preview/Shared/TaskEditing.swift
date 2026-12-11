import Foundation

/// Toggles the task on a source line (docs/07). In the real app this is `TasksKit`; the prototype
/// only needs the click -> Swift -> text edit -> re-render round trip.
enum TaskEditing {
    // All token boundaries come from task-grammar.json (shared with the JS renderer), so the editor
    // and the preview agree on what a `done:` token, a block ID or a task checkbox is.
    private static let grammar = TaskGrammar.shared
    private static let prefix = grammar.regex("taskState", prefix: #"^((?:[ \t]*>)*[ \t]*(?:[-*+]|\d+[.)])[ \t]+)"#)
    private static let doneToken = grammar.regex("done")
    private static let blockID = grammar.regex("blockId")
    private static let codeSpan = try! NSRegularExpression(pattern: #"(?<!`)(`+)(?!`).+?(?<!`)\1(?!`)"#)

    /// `done:` tokens that are real metadata (not inside an inline code span), each extended backwards
    /// over the spaces in front of it so that removing the range leaves no double space.
    private static func doneMatches(in s: String) -> [NSRange] {
        let ns = s as NSString
        let full = NSRange(location: 0, length: ns.length)
        let code = codeSpan.matches(in: s, range: full).map(\.range)
        return doneToken.matches(in: s, range: full).map(\.range).filter { r in
            !code.contains { NSIntersectionRange($0, r).length > 0 }
        }.map { r in
            var start = r.location
            while start > 0, [" ", "\t"].contains(ns.substring(with: NSRange(location: start - 1, length: 1))) { start -= 1 }
            return NSRange(location: start, length: NSMaxRange(r) - start)
        }
    }

    /// Returns the new text of the line, or nil when the line is not a task.
    static func toggled(line: String, today: String) -> String? {
        let ns = line as NSString
        guard let m = prefix.firstMatch(in: line, range: NSRange(location: 0, length: ns.length)) else { return nil }
        let stateRange = m.range(at: 2)
        let old = ns.substring(with: stateRange)
        var out = line
        switch old {
        case "x", "X":
            out = ns.replacingCharacters(in: stateRange, with: " ")
            for r in doneMatches(in: out).reversed() { out = (out as NSString).replacingCharacters(in: r, with: "") }
        default: // open, in progress and cancelled become done
            out = ns.replacingCharacters(in: stateRange, with: "x")
            let nsOut = out as NSString
            if doneMatches(in: out).isEmpty {
                // `done:` goes before a trailing block ID so the ID stays last
                if let b = blockID.firstMatch(in: out, range: NSRange(location: 0, length: nsOut.length)) {
                    out = nsOut.replacingCharacters(in: NSRange(location: b.range.location, length: 0), with: "done:\(today) ")
                } else {
                    let trimmed = out.replacingOccurrences(of: #"[ \t]+$"#, with: "", options: .regularExpression)
                    out = trimmed + " done:\(today)"
                }
            }
        }
        return out
    }

    /// Toggles the task on `line` (0-based) of `text`, preserving every other character.
    static func toggle(in text: String, line: Int, today: String) -> (text: String, range: NSRange, replacement: String)? {
        guard line >= 0 else { return nil } // a line number comes from the page and may be forged
        let ns = text as NSString
        var index = 0
        var current = 0
        while current < line {
            let r = ns.lineRange(for: NSRange(location: index, length: 0))
            index = NSMaxRange(r)
            current += 1
            if index >= ns.length { return nil }
        }
        let full = ns.lineRange(for: NSRange(location: index, length: 0))
        var content = ns.substring(with: full)
        var ending = ""
        // `\r\n` is ONE Character in Swift, so test isNewline instead of comparing with "\n" / "\r"
        while let last = content.last, last.isNewline {
            ending = String(last) + ending
            content.removeLast()
        }
        guard let new = toggled(line: content, today: today) else { return nil }
        let range = NSRange(location: full.location, length: (content as NSString).length)
        return (ns.replacingCharacters(in: range, with: new), range, new)
    }

    static func todayString() -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        f.locale = Locale(identifier: "en_US_POSIX")
        return f.string(from: Date())
    }
}
