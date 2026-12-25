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

    /// The note with `date` checked: unchanged when it is already there, nil when a line cannot be added so that
    /// it would be read (a block that is never closed swallows the end of the note). A note without the heading
    /// gets it at its end.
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
        return HabitRecord(note: result).days.contains(date) ? result : nil
    }

    /// The note without the lines of `date`; unchanged when there is none. Lines nested under them stay.
    public static func unchecking(_ date: TaskDate, in note: String) -> String {
        var lines = splitLines(note)
        let found = RecordScan(lines).items.filter { $0.entry.date == date }
        for item in found.reversed() {
            let removed = lines.remove(at: item.entry.lineNumber)
            // A note without a final newline stays without one.
            if removed.ending.isEmpty, item.entry.lineNumber == lines.count, !lines.isEmpty {
                lines[lines.count - 1].ending = ""
            }
        }
        return found.isEmpty ? note : joined(lines)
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

/// The items of the record and where its heading is.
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

    /// The level of the record's heading the scan is under.
    private var level: Int?
    private var records = 0
    private var fence: (char: Unicode.Scalar, length: Int)?
    private var inHTMLComment = false
    private var inComment = false
    /// The `%%` left in the note: an opener needs one more to be closed by.
    private var markersLeft = 0
    private var content: Int?
    private var paragraph: String?

    init(_ lines: [SourceLine]) {
        let body = lines.indices.dropFirst(frontmatterLength(of: lines))
        markersLeft = body.reduce(0) { $0 + commentMarkers(lines[$1].content).count }
        for number in body {
            read(lines[number].content, number)
        }
    }

    private mutating func read(_ s: Scalars, _ number: Int) {
        let first = skipSpaces(s, Cursor())
        let rest = String(String.UnicodeScalarView(s[first.index...]))
        if skipsBlock(s, first, rest) {
            markersLeft -= commentMarkers(s).count
            return
        }
        // A line that starts inside a `%%` comment is not read; one that opens it is, up to there.
        let startsInComment = inComment
        defer { toggleComments(s) }
        if startsInComment { return }
        let text = paragraph
        paragraph = nil
        guard !rest.isEmpty else { return }
        // Nested under the last item: its continuation, whatever it looks like.
        if let content, first.column >= content {
            if items.last?.end == number { items[items.count - 1].end = number + 1 }
            return
        }
        if first.column < 4 {
            if opensBlock(s, first, rest) || readsHeading(s, first, rest, above: text, at: number) { return }
            if let end = scanBulletEnd(s, from: first.index), end < s.count, isSpace(s[end]) {
                readItem(s, number, from: skipSpaces(s, Cursor(index: end, column: first.column + end - first.index)))
                return
            }
        }
        content = nil
        paragraph = rest.hasPrefix("%%") ? nil : rest.trimmingCharacters(in: .whitespaces)
    }

    /// `%%` anywhere outside code spans, as for tasks; one that is never closed is plain text.
    private mutating func toggleComments(_ s: Scalars) {
        // The markers of the line that opens a code block or an HTML comment are its text.
        let opensOther = fence != nil || inHTMLComment
        for _ in commentMarkers(s) {
            markersLeft -= 1
            if !opensOther, inComment || markersLeft > 0 { inComment.toggle() }
        }
    }

    /// A line inside a code block or a comment.
    private mutating func skipsBlock(_ s: Scalars, _ first: Cursor, _ rest: String) -> Bool {
        if let open = fence {
            if closes(open, s, first) { fence = nil }
            return true
        }
        guard inHTMLComment else { return false }
        if rest.contains("-->") { inHTMLComment = false }
        return true
    }

    private func closes(_ open: (char: Unicode.Scalar, length: Int), _ s: Scalars, _ first: Cursor) -> Bool {
        guard first.column < 4, let run = opensFence(s, from: first.index) else { return false }
        return run.char == open.char && run.length >= open.length
            && s[(first.index + run.length)...].allSatisfy(isSpace)
    }

    private mutating func opensBlock(_ s: Scalars, _ first: Cursor, _ rest: String) -> Bool {
        if let open = opensFence(s, from: first.index) {
            fence = open
        } else if rest.hasPrefix("<!--") {
            inHTMLComment = !rest.dropFirst(4).contains("-->")
        } else {
            return false
        }
        return true
    }

    private mutating func readsHeading(
        _ s: Scalars, _ first: Cursor, _ rest: String, above text: String?, at number: Int
    ) -> Bool {
        if isHeading(s, at: first.index) {
            let hashes = rest.prefix { $0 == "#" }.count
            enter(hashes, title(rest.dropFirst(hashes)), at: number)
        } else if let text, isSetextUnderline(s, at: first.index) {
            enter(s[first.index] == "=" ? 1 : 2, text, at: number)
        } else {
            return false
        }
        return true
    }

    private mutating func readItem(_ s: Scalars, _ number: Int, from start: Cursor) {
        content = start.column
        guard level != nil, let date = date(s, at: start.index) else { return }
        let note = String(String.UnicodeScalarView(s[(start.index + 10)...]))
        let entry = HabitEntry(date: date, note: note.trimmingCharacters(in: .whitespaces), lineNumber: number)
        let prefix = String(String.UnicodeScalarView(s[..<start.index]))
        items.append(Item(entry: entry, prefix: prefix, end: number + 1, isInFirstRecord: records == 1))
    }

    /// The date at `index`, ending at a space, punctuation or the end of the line.
    private func date(_ s: Scalars, at index: Int) -> TaskDate? {
        guard let date = TaskDate.parse(s, at: index) else { return nil }
        let next = index + 10
        return next == s.count || isSpace(s[next]) || ",;:.()".unicodeScalars.contains(s[next]) ? date : nil
    }

    /// A heading text without the closing `#`.
    private func title(_ text: Substring) -> String {
        var title = text.trimmingCharacters(in: .whitespaces)
        let trimmed = title.reversed().drop { $0 == "#" }
        if trimmed.isEmpty || trimmed.first == " " {
            title = String(trimmed.reversed()).trimmingCharacters(in: .whitespaces)
        }
        return title
    }

    /// Where the record starts and ends: the only place that knows which heading it is.
    private mutating func enter(_ depth: Int, _ title: String, at number: Int) {
        content = nil
        if title.lowercased() == HabitRecord.heading {
            records += 1
            level = depth
            if headingLine == nil { headingLine = number }
        } else if let current = level, depth <= current {
            level = nil
        }
    }
}
