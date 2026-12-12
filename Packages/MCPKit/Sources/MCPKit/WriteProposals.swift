import Foundation
import VaultKit

/// A line diff as the proposal notes show it (docs/13, "jen návrhy"). `AgentKit` has `LineDiff` for the panel of the
/// app, but `AgentKit` needs Security and `Process` and does not build on Linux, where `note62d` runs; this is the
/// part that is needed here (common lines at both ends are cut, the middle is compared with the longest common
/// subsequence, a middle that is too large is one removed and one added block).
enum TextDiff {
    enum Kind { case same, added, removed }
    struct Line { var kind: Kind; var text: String }

    static let maxCells = 4_000_000

    static func lines(old: String, new: String) -> [Line] {
        let a = split(old)
        let b = split(new)
        var start = 0
        while start < a.count, start < b.count, a[start] == b[start] { start += 1 }
        var endA = a.count
        var endB = b.count
        while endA > start, endB > start, a[endA - 1] == b[endB - 1] {
            endA -= 1
            endB -= 1
        }
        var result = a[..<start].map { Line(kind: .same, text: $0) }
        result += middle(Array(a[start..<endA]), Array(b[start..<endB]))
        result += a[endA...].map { Line(kind: .same, text: $0) }
        return result
    }

    private static func split(_ text: String) -> [String] {
        guard !text.isEmpty else { return [] }
        var parts = text.replacingOccurrences(of: "\r\n", with: "\n").split(
            separator: "\n", omittingEmptySubsequences: false
        ).map(String.init)
        if parts.last == "" { parts.removeLast() }
        return parts
    }

    private static func middle(_ a: [String], _ b: [String]) -> [Line] {
        if a.isEmpty { return b.map { Line(kind: .added, text: $0) } }
        if b.isEmpty { return a.map { Line(kind: .removed, text: $0) } }
        guard (a.count + 1) * (b.count + 1) <= maxCells else {
            return a.map { Line(kind: .removed, text: $0) } + b.map { Line(kind: .added, text: $0) }
        }
        // Lines are compared as numbers: the table below is read a million times, a string compare each time is slow.
        var numbers: [String: Int] = [:]
        func number(_ line: String) -> Int {
            if let known = numbers[line] { return known }
            numbers[line] = numbers.count
            return numbers.count - 1
        }
        let ids = a.map(number)
        let idsB = b.map(number)
        let width = b.count + 1
        var table = [UInt32](repeating: 0, count: (a.count + 1) * width)
        for i in stride(from: a.count - 1, through: 0, by: -1) {
            for j in stride(from: b.count - 1, through: 0, by: -1) {
                table[i * width + j] =
                    ids[i] == idsB[j]
                    ? table[(i + 1) * width + j + 1] + 1 : max(table[(i + 1) * width + j], table[i * width + j + 1])
            }
        }
        var result: [Line] = []
        var i = 0
        var j = 0
        while i < a.count, j < b.count {
            if ids[i] == idsB[j] {
                result.append(Line(kind: .same, text: a[i]))
                i += 1
                j += 1
            } else if table[(i + 1) * width + j] >= table[i * width + j + 1] {
                result.append(Line(kind: .removed, text: a[i]))
                i += 1
            } else {
                result.append(Line(kind: .added, text: b[j]))
                j += 1
            }
        }
        while i < a.count {
            result.append(Line(kind: .removed, text: a[i]))
            i += 1
        }
        while j < b.count {
            result.append(Line(kind: .added, text: b[j]))
            j += 1
        }
        return result
    }

    /// The diff as text: `+` added, `-` removed, a space for the three lines of context around a change, `@@` where
    /// lines are left out.
    static func unified(old: String, new: String, context: Int = 3) -> String {
        let all = lines(old: old, new: new)
        var keep = [Bool](repeating: false, count: all.count)
        for (index, line) in all.enumerated() where line.kind != .same {
            for near in max(0, index - context)...min(all.count - 1, index + context) { keep[near] = true }
        }
        var output: [String] = []
        var skipping = false
        for (index, line) in all.enumerated() {
            guard keep[index] else {
                if !skipping { output.append("@@") }
                skipping = true
                continue
            }
            skipping = false
            switch line.kind {
            case .same: output.append(" " + line.text)
            case .added: output.append("+" + line.text)
            case .removed: output.append("-" + line.text)
            }
        }
        return output.joined(separator: "\n")
    }

    static func counts(old: String, new: String) -> (added: Int, removed: Int) {
        let all = lines(old: old, new: new)
        return (all.filter { $0.kind == .added }.count, all.filter { $0.kind == .removed }.count)
    }
}

/// The note a proposal becomes: front matter that says who proposed what and where, a short description and the diff.
/// The reader (the owner, in the app or in any editor) applies the change by hand or deletes the note.
struct ProposalNote {
    var token: String
    var tool: String
    var target: String
    var destination: String?
    var created: Date
    var summary: String
    /// The diff to show; nil for a proposal without text (a move).
    var diff: String?

    var title: String {
        let name = VaultPath.name(of: target)
        return "Proposal: \(tool) \(name.hasSuffix(".md") ? String(name.dropLast(3)) : name)"
    }

    var text: String {
        var lines = [
            "---",
            "type: agent-proposal",
            "status: pending",
            "token: \(Self.quoted(token))",
            "tool: \(tool)",
            "target: \(Self.quoted(target))",
        ]
        if let destination { lines.append("destination: \(Self.quoted(destination))") }
        lines += ["created: \(created.isoString)", "---", "", "# \(title)", "", summary, ""]
        if let diff {
            let fence = String(repeating: "`", count: max(3, longestBacktickRun(in: diff) + 1))
            lines += ["\(fence)diff", diff, fence, ""]
        }
        return lines.joined(separator: "\n")
    }

    private func longestBacktickRun(in text: String) -> Int {
        var longest = 0
        var current = 0
        for character in text {
            current = character == "`" ? current + 1 : 0
            longest = max(longest, current)
        }
        return longest
    }

    /// A YAML double-quoted scalar.
    static func quoted(_ text: String) -> String {
        var result = "\""
        for scalar in text.unicodeScalars {
            switch scalar {
            case "\"": result += "\\\""
            case "\\": result += "\\\\"
            case "\n": result += "\\n"
            case "\r", "\t": result += " "
            default:
                result.unicodeScalars.append(scalar.value < 0x20 ? " " : scalar)
            }
        }
        return result + "\""
    }
}
