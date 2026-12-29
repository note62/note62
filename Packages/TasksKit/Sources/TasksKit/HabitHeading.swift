import Foundation

/// How the heading of the record is shown (docs/07): as the word of the language of the app, only in a habit.
extension HabitRecord {
    /// Whether the note is a habit: the key `habit` at the top level of its frontmatter.
    public static func isHabit(note: String) -> Bool {
        var lines = note.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).makeIterator()
        guard var first = lines.next() else { return false }
        if first.hasPrefix("\u{FEFF}") { first = first.dropFirst() }
        guard first.trimmingCharacters(in: .whitespaces) == "---" else { return false }
        var found = false
        while let line = lines.next() {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed == "---" || trimmed == "..." { return found }
            if line.wholeMatch(of: /(habit|"habit"|'habit')[ \t]*:([ \t].*)?/) != nil { found = true }
        }
        return false
    }

    /// The UTF-16 range of `!record` in an ATX heading line that has nothing else, `nil` for any other line.
    public static func headingWord(inLine line: String) -> NSRange? {
        let pattern = #"^(?:[ \t]{0,3}>[ \t]?)* {0,3}#{1,6}[ \t]+(!record)(?:[ \t]+#+)?[ \t]*\r?\n?$"#
        guard let expression = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive),
            let match = expression.firstMatch(in: line, range: NSRange(location: 0, length: line.utf16.count))
        else { return nil }
        return match.range(at: 1)
    }
}
