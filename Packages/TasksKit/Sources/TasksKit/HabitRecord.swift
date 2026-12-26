import Foundation

/// One line of the record: `- 2026-12-22 bike, 40 min`.
public struct HabitEntry: Sendable, Hashable {
    public let date: TaskDate
    /// What follows the date, empty when nothing does.
    public let note: String
    /// 0-based line in the note.
    public let lineNumber: Int
}

/// The record of a habit: the list under the heading `!record`, the same in every language (any level, compared
/// without case). Only list items that start with a date count; everything else is ignored and never rewritten.
/// Code blocks, comments and nested items are not read. With more such headings all are read and the first is
/// written to.
public struct HabitRecord: Sendable, Hashable {
    /// The text of the record's heading.
    public static let heading = "!record"

    /// In the order of the note.
    public let entries: [HabitEntry]
    /// A date listed twice counts once.
    public var days: Set<TaskDate> { Set(entries.map(\.date)) }

    public init(note: String) {
        entries = RecordScan(splitLines(note)).items.map(\.entry)
    }

    /// The note with `date` checked; unchanged when it is already there.
    ///
    /// Nil is a refusal: no edit was found after which exactly the days of before and `date` count (a block that is
    /// never closed swallows the new line, or the line would change what the text below it is). The caller keeps
    /// the note as it is and tells the user that the day could not be saved.
    public static func checking(
        _ date: TaskDate, comment: String = "", in note: String
    ) -> String? {
        var lines = splitLines(note)
        let scan = RecordScan(lines)
        if scan.items.contains(where: { $0.entry.date == date }) { return note }
        let newline = dominantEnding(lines)
        let finalNewline = lines.last.map { !$0.ending.isEmpty } ?? true
        let text = comment.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        let suffix = "\(date)" + (text.isEmpty ? "" : " " + text)

        var new: [String] = []
        let position: Int
        // Only the first record is written to.
        let own = scan.items.filter(\.isInFirstRecord)
        if let first = own.first, let last = own.last {
            // The list keeps its direction; newest first when one day cannot tell.
            let ascending = first.entry.date < last.entry.date
            let next = own.first { ascending ? $0.entry.date > date : $0.entry.date < date }
            position = next?.entry.lineNumber ?? last.end
            new = [(next ?? last).prefix + suffix]
        } else if let line = scan.headingLine {
            var after = line + 1
            if after < lines.count, lines[after].isBlank { after += 1 }
            position = after
            new = ["- " + suffix]
            // Text right below would continue the new item.
            if after < lines.count, !lines[after].isBlank { new.append("") }
        } else {
            position = lines.count
            if let last = lines.last, !last.isBlank { new.append("") }
            new.append("## " + heading)
            new.append("- " + suffix)
        }

        if position == lines.count, !lines.isEmpty, !finalNewline { lines[lines.count - 1].ending = newline }
        var added = new.map { SourceLine(content: Array($0.unicodeScalars), ending: newline) }
        if position == lines.count, !finalNewline { added[added.count - 1].ending = "" }
        lines.insert(contentsOf: added, at: position)
        let result = joined(lines)
        let expected = Set(scan.items.map(\.entry.date)).union([date])
        return HabitRecord(note: result).days == expected ? result : nil
    }

    /// The note without the lines of `date`; unchanged when there is none. Lines nested under them stay.
    ///
    /// Nil is a refusal: without these lines other days would count than the ones of before without `date`. The
    /// caller keeps the note as it is and tells the user that the day could not be saved.
    public static func unchecking(_ date: TaskDate, in note: String) -> String? {
        var lines = splitLines(note)
        let scan = RecordScan(lines)
        let found = scan.items.filter { $0.entry.date == date }
        if found.isEmpty { return note }
        for item in found.reversed() {
            let removed = lines.remove(at: item.entry.lineNumber)
            // A note without a final newline stays without one.
            if removed.ending.isEmpty, item.entry.lineNumber == lines.count, !lines.isEmpty {
                lines[lines.count - 1].ending = ""
            }
        }
        let result = joined(lines)
        let expected = Set(scan.items.map(\.entry.date)).subtracting([date])
        return HabitRecord(note: result).days == expected ? result : nil
    }

    private static func joined(_ lines: [SourceLine]) -> String {
        var result = String.UnicodeScalarView()
        for line in lines {
            result.append(contentsOf: line.content)
            result.append(contentsOf: line.ending.unicodeScalars)
        }
        return String(result)
    }

    private static func dominantEnding(_ lines: [SourceLine]) -> String {
        var counts: [String: Int] = [:]
        var order: [String] = []
        for line in lines where !line.ending.isEmpty {
            if counts[line.ending] == nil { order.append(line.ending) }
            counts[line.ending, default: 0] += 1
        }
        let most = counts.values.max()
        return order.first { counts[$0] == most } ?? "\n"
    }
}

extension SourceLine {
    fileprivate var isBlank: Bool { content.allSatisfy(isSpace) }
}

/// The items of the record and where its heading is. The blocks of the note (nesting, code, math, comments,
/// headings) are read by the scanner of tasks, so both agree on what a line is.
private struct RecordScan {
    struct Item {
        var entry: HabitEntry
        /// Indentation, bullet and the space after it, as written.
        var prefix: String
        /// The line after the item and the lines nested under it.
        var end: Int
        var isInFirstRecord: Bool
    }

    var items: [Item] = []
    /// The line of the first heading of the record (its underline for a setext one).
    var headingLine: Int?

    init(_ lines: [SourceLine]) {
        let scan = TaskItem.scanDocument(lines)
        let records = records(scan.headings, end: lines.count)
        headingLine = records.first?.lowerBound
        for item in scan.items {
            let s = lines[item.line].content
            guard let record = records.firstIndex(where: { $0.contains(item.line) }),
                let date = date(s, at: item.textStart)
            else { continue }
            let note = String(String.UnicodeScalarView(s[(item.textStart + 10)...]))
            let entry = HabitEntry(date: date, note: note.trimmingCharacters(in: .whitespaces), lineNumber: item.line)
            let prefix = String(String.UnicodeScalarView(s[..<item.textStart]))
            items.append(Item(entry: entry, prefix: prefix, end: item.end, isInFirstRecord: record == 0))
        }
    }

    /// The lines of every record, from its heading on: the only place that knows which heading it is.
    private func records(_ headings: [ScannedHeading], end: Int) -> [Range<Int>] {
        var result: [Range<Int>] = []
        var open: (line: Int, level: Int)?
        for heading in headings {
            let isRecord = heading.title.lowercased() == HabitRecord.heading
            if let current = open, isRecord || heading.level <= current.level {
                result.append(current.line..<heading.line)
                open = nil
            }
            if isRecord { open = (heading.line, heading.level) }
        }
        if let open { result.append(open.line..<end) }
        return result
    }

    /// The date at `index`, ending at a space, punctuation or the end of the line.
    private func date(_ s: Scalars, at index: Int) -> TaskDate? {
        guard let date = TaskDate.parse(s, at: index) else { return nil }
        let next = index + 10
        return next == s.count || isSpace(s[next]) || ",;:.()".unicodeScalars.contains(s[next]) ? date : nil
    }
}

/// A list item outside every other list and quote.
struct ScannedItem {
    var line: Int
    /// The scalar where its text starts, behind the bullet and the spaces.
    var textStart: Int
    /// The line after the last non-blank line that belongs to it.
    var end: Int
}

struct ScannedHeading {
    var line: Int
    var level: Int
    var title: String

    init(line: Int, level: Int, title: String) {
        self.line = line
        self.level = level
        self.title = title
    }

    /// An ATX heading that starts at `start`, without the closing `#`.
    init(atx s: Scalars, at start: Int, line: Int) {
        let text = String(String.UnicodeScalarView(s[start...]))
        let hashes = text.prefix { $0 == "#" }.count
        var title = text.dropFirst(hashes).trimmingCharacters(in: .whitespaces)
        let trimmed = title.reversed().drop { $0 == "#" }
        if trimmed.first?.isWhitespace != false {
            title = String(trimmed.reversed()).trimmingCharacters(in: .whitespaces)
        }
        self.init(line: line, level: hashes, title: title)
    }
}

extension DocumentScan {
    mutating func forgetParagraph(unless continues: Bool) {
        if !continues { paragraphStart = nil }
    }

    /// Records the list item that was just opened, when it is in no other list or quote. One that starts with
    /// indented code (five or more columns behind the bullet) has no text of its own.
    mutating func outlineItem(_ number: Int, textStart: Int, isCode: Bool) {
        guard stack.count == 1, !isCode else { return }
        stack[0].item = items.count
        items.append(ScannedItem(line: number, textStart: textStart, end: number + 1))
    }

    /// Records the heading that the underline on line `number` makes of the whole paragraph above it.
    mutating func outlineSetextHeading(_ number: Int, level: Int) {
        guard stack.isEmpty, let start = paragraphStart else { return }
        let title = lines[start..<number]
            .map { String(String.UnicodeScalarView($0.content)).trimmingCharacters(in: .whitespaces) }
            .joined(separator: " ")
        headings.append(ScannedHeading(line: number, level: level, title: title))
    }
}
