import Foundation
import MarkdownKit
import TasksKit
import Testing

/// The record of a habit (`TasksKit`) must see the headings and list items that the app shows (`MarkdownKit`).
/// Both read the same synthetic notes, made of lines that are hard to tell apart.
@Suite struct HabitRecordParityTests {
    /// `@` stands for a date that is different on every line.
    private static let lines = [
        "## !record", "## !record", "## !record\t##", "### !Record #", "# Other", "!record", "Notes", "---", "===",
        "- @", "- @", "* @ note", "1. @", "-     @", "-\t\t@", "  - @", "    - @", "> - @", "- a", "  more", "text",
        "", "```", "~~~", "$$", "%%", "text %% x", "`%%`", "<!--", "-->", "> quote", "[a]: b", "| a |", "| - |",
    ]

    /// A fixed sequence, so a difference can be found again.
    private struct Sequence: RandomNumberGenerator {
        var state: UInt64 = 1325

        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var value = state
            value = (value ^ (value >> 30)) &* 0xBF58_476D_1CE4_E5B9
            value = (value ^ (value >> 27)) &* 0x94D0_49BB_1331_11EB
            return value ^ (value >> 31)
        }
    }

    /// The lines of the days as `MarkdownKit` reads the note: items without indentation, under a `!record`
    /// heading that is in no list or quote.
    private func shownDays(_ note: String) -> [Int] {
        let document = MarkdownDocument(note)
        let lines = note.split(separator: "\n", omittingEmptySubsequences: false)
        var headings: [Int: (level: Int, title: String)] = [:]
        var markers: [Int: Int] = [:]
        for token in document.tokens where token.kind == .listMarker {
            let line = document.line(at: token.range.lowerBound)
            if token.range.lowerBound == document.lineContentRange(line).lowerBound {
                markers[line] = token.range.count
            }
        }
        // A heading in a list item has the marker on its line, one in a quote starts with `>`.
        for heading in document.headings {
            let number = heading.location.line
            guard markers[number] == nil, !lines[number].hasPrefix(">") else { continue }
            headings[number] = (heading.level, heading.text.lowercased())
        }
        var result: [Int] = []
        var level: Int?
        for (number, line) in lines.enumerated() {
            if let heading = headings[number] {
                if heading.title == "!record" {
                    level = heading.level
                } else if let current = level, heading.level <= current {
                    level = nil
                }
            }
            guard level != nil, let marker = markers[number] else { continue }
            let rest = line.dropFirst(marker)
            let text = rest.drop(while: \.isWhitespace)
            // Five or more columns behind the marker start a code block.
            let columns = rest.prefix(while: \.isWhitespace).reduce(0) { column, space in
                space == "\t" ? column + 4 - (column + marker) % 4 : column + 1
            }
            if columns <= 4, text.hasPrefix("2026-") { result.append(number) }
        }
        return result
    }

    private func readDays(_ note: String) -> [Int] {
        let lines = note.split(separator: "\n", omittingEmptySubsequences: false)
        return HabitRecord(note: note).entries.map(\.lineNumber).filter { lines[$0].first?.isWhitespace != true }
    }

    @Test func seesTheSameDaysAsTheAppShows() {
        var random = Sequence()
        var different: [String] = []
        for _ in 0..<20_000 {
            var note = ["## !record"]
            for number in 1...Int.random(in: 2...9, using: &random) {
                let line = Self.lines.randomElement(using: &random)!
                note.append(line.replacingOccurrences(of: "@", with: "2026-12-\(number + 10)"))
            }
            if Bool.random(using: &random) { note.removeFirst() }
            let text = note.joined(separator: "\n") + "\n"
            if shownDays(text) != readDays(text) { different.append(text) }
        }
        let shortest = Set(different).sorted { ($0.count, $0) < ($1.count, $1) }.prefix(12)
        #expect(different.isEmpty, "\(different.count) notes differ: \(shortest.map { $0.debugDescription })")
    }
}
