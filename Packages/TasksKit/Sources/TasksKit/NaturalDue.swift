import Foundation

/// The words of one language for relative dates (docs/07, "Přirozený termín"). A language is one table; another
/// language is another table in ``NaturalDue/tables``, nothing else changes. Words are written in lower case and
/// without diacritics (the text is folded the same way before it is compared).
public struct NaturalDueTable: Sendable {
    /// ISO code of the language (`cs`, `en`).
    public let language: String
    /// Phrases for a day counted from today: `today` is 0, `next week` is 7.
    let offsets: [[String]: Int]
    /// Names of the days of the week; the day is the next one after today (never today itself).
    let weekdays: [String: TaskWeekday]
    /// Words that start "in N days": `in`, `za`.
    let inWords: Set<String>
    /// Words for a unit after the number, with the number of days one unit has (`days` 1, `weeks` 7).
    let units: [String: Int]
    /// Words in front of a day that belong to it and are replaced with it (`on friday`, `v pátek`).
    let prefixes: Set<String>

    /// A phrase as a list of its words, so that spaces and punctuation between them do not matter.
    static func words(_ phrase: String) -> [String] { phrase.split(separator: " ").map(String.init) }
}

/// A relative date found in the text of a task.
public struct NaturalDueMatch: Sendable, Equatable {
    /// What was found, including the word in front that belongs to it (`v pátek`).
    public let range: Range<String.Index>
    public let date: TaskDate
}

/// Reads relative dates typed into the text of a task (`zítra`, `in 3 days`, `pátek`, `20. 12.`) and writes them as
/// the token `@YYYY-MM-DD` of the grammar. A pure function of the text, the day of "today" and the language, so
/// that tests do not depend on the clock.
public enum NaturalDue {
    public static let tables: [NaturalDueTable] = [czech, english]

    /// The table of the language of `locale`; a language without a table uses English.
    public static func table(for locale: Locale) -> NaturalDueTable {
        let code = locale.language.languageCode?.identifier
        return tables.first { $0.language == code } ?? english
    }

    // MARK: Tables

    static let czech = NaturalDueTable(
        language: "cs",
        offsets: [
            ["dnes"]: 0, ["dneska"]: 0, ["zitra"]: 1, ["pozitri"]: 2,
            ["pristi", "tyden"]: 7, ["za", "tyden"]: 7,
        ],
        weekdays: [
            "pondeli": .mon, "utery": .tue, "streda": .wed, "stredu": .wed, "ctvrtek": .thu, "patek": .fri,
            "sobota": .sat, "sobotu": .sat, "nedele": .sun, "nedeli": .sun,
        ],
        inWords: ["za"],
        units: ["den": 1, "dny": 1, "dni": 1, "tyden": 7, "tydny": 7, "tydnu": 7],
        prefixes: ["v", "ve", "na"])

    static let english = NaturalDueTable(
        language: "en",
        offsets: [
            ["today"]: 0, ["tomorrow"]: 1, ["next", "week"]: 7, ["in", "a", "week"]: 7,
        ],
        weekdays: [
            "monday": .mon, "tuesday": .tue, "wednesday": .wed, "thursday": .thu, "friday": .fri,
            "saturday": .sat, "sunday": .sun,
        ],
        inWords: ["in"],
        units: ["day": 1, "days": 1, "week": 7, "weeks": 7],
        prefixes: ["on"])

    // MARK: Finding

    /// The first relative date in `text`, or `nil`. Code spans, `#tags`, `@tokens` and links are left alone.
    public static func find(in text: String, today: TaskDate, locale: Locale = .current) -> NaturalDueMatch? {
        let table = table(for: locale)
        let words = Self.words(in: text)
        var best: NaturalDueMatch?
        var index = 0
        while index < words.count {
            if let found = match(words, at: index, table: table, today: today, text: text) {
                best = found
                break
            }
            index += 1
        }
        guard let numeric = numericMatch(in: text, today: today, locale: locale) else { return best }
        if let word = best, word.range.lowerBound <= numeric.range.lowerBound { return word }
        return numeric
    }

    /// The text with the first relative date replaced by its token, and that date; `nil` when there is none.
    public static func replacing(
        in text: String, today: TaskDate, locale: Locale = .current
    ) -> (text: String, date: TaskDate)? {
        guard let found = find(in: text, today: today, locale: locale) else { return nil }
        var result = text
        // The token needs a space (or the end) behind it: a full stop after `@2026-12-20` is not part of the grammar.
        let after = result[found.range.upperBound...]
        let separator = after.first.map { $0.isWhitespace ? "" : " " } ?? ""
        result.replaceSubrange(found.range, with: "@\(found.date)" + separator)
        return (result, found.date)
    }

    // MARK: Words

    private struct Word {
        let folded: String
        let range: Range<String.Index>
    }

    private static func words(in text: String) -> [Word] {
        var result: [Word] = []
        var start: String.Index?
        var index = text.startIndex
        while index < text.endIndex {
            let character = text[index]
            let inside = character.isLetter || character.isNumber
            if inside, start == nil { start = index }
            if !inside, let from = start {
                result.append(word(text, from..<index))
                start = nil
            }
            index = text.index(after: index)
        }
        if let from = start { result.append(word(text, from..<text.endIndex)) }
        return result
    }

    private static func word(_ text: String, _ range: Range<String.Index>) -> Word {
        Word(
            folded: text[range].folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil),
            range: range)
    }

    /// Whether the words `from..<to` follow each other with only spaces between them.
    private static func adjacent(_ words: [Word], _ from: Int, _ to: Int, in text: String) -> Bool {
        guard from + 1 < to else { return true }
        for i in from..<(to - 1) where text[words[i].range.upperBound..<words[i + 1].range.lowerBound] != " " {
            return false
        }
        return true
    }

    private static func match(
        _ words: [Word], at start: Int, table: NaturalDueTable, today: TaskDate, text: String
    ) -> NaturalDueMatch? {
        guard isPlain(words[start].range.lowerBound, in: text) else { return nil }
        var length = 0
        var date: TaskDate?
        let rest = words[start...].map(\.folded)
        // The longest phrase first.
        for (phrase, offset) in table.offsets.sorted(by: { $0.key.count > $1.key.count })
        where rest.starts(with: phrase) {
            length = phrase.count
            date = today.adding(days: offset)
            break
        }
        if date == nil, let weekday = table.weekdays[rest[0]] {
            length = 1
            date = next(weekday, after: today)
        }
        // `in 3 days`, `za 2 tydny`
        if date == nil, table.inWords.contains(rest[0]), rest.count >= 3 {
            if let count = Int(rest[1]), (1...999).contains(count), let days = table.units[rest[2]] {
                length = 3
                date = today.adding(days: count * days)
            }
        }
        guard let date, adjacent(words, start, start + length, in: text) else { return nil }
        var first = start
        // The word in front (`v pátek`) is part of the date: the token replaces both.
        if start > 0, table.prefixes.contains(words[start - 1].folded) {
            if adjacent(words, start - 1, start + 1, in: text) { first = start - 1 }
        }
        return NaturalDueMatch(
            range: words[first].range.lowerBound..<words[start + length - 1].range.upperBound, date: date)
    }

    /// Whether a word at `index` is plain text: not behind `#` or `@`, not in a code span or a link target.
    private static func isPlain(_ index: String.Index, in text: String) -> Bool {
        if index > text.startIndex {
            let before = text[text.index(before: index)]
            if "#@/\\_-:".contains(before) { return false }
        }
        if text[..<index].filter({ $0 == "`" }).count % 2 == 1 { return false }
        return true
    }

    /// The first weekday strictly after `date`.
    static func next(_ weekday: TaskWeekday, after date: TaskDate) -> TaskDate? {
        for offset in 1...7 {
            if let day = date.adding(days: offset), day.weekday == weekday { return day }
        }
        return nil
    }

    // MARK: Numeric dates

    /// A day and a month as the locale writes them (`20. 12.`, `12/20`), optionally with a year. A day that has
    /// passed this year is next year's. `1.5` is not a date: a dot needs a dot after the month or a year.
    private static func numericMatch(in text: String, today: TaskDate, locale: Locale) -> NaturalDueMatch? {
        let dayFirst = daysComeFirst(locale)
        let pattern = #"(?<![\d./])(\d{1,2})\s*([./])\s*(\d{1,2})(?:\s*[./]\s*(\d{4})|(\.))?(?![\d/])"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let whole = NSRange(text.startIndex..., in: text)
        for found in regex.matches(in: text, range: whole) {
            guard let range = Range(found.range, in: text), isPlain(range.lowerBound, in: text) else { continue }
            func number(_ group: Int) -> Int? {
                Range(found.range(at: group), in: text).flatMap { Int(text[$0]) }
            }
            guard let first = number(1), let second = number(3) else { continue }
            let separator = Range(found.range(at: 2), in: text).map { String(text[$0]) } ?? ""
            let hasDot = found.range(at: 5).location != NSNotFound
            let year = number(4)
            if separator == "." && !hasDot && year == nil { continue }
            let (day, month) = dayFirst ? (first, second) : (second, first)
            var date: TaskDate?
            if let year {
                date = TaskDate(year: year, month: month, day: day)
            } else {
                date = TaskDate(year: today.year, month: month, day: day)
                if let candidate = date, candidate < today {
                    date = TaskDate(year: today.year + 1, month: month, day: day)
                }
            }
            if let date { return NaturalDueMatch(range: range, date: date) }
        }
        return nil
    }

    /// Whether the locale writes the day before the month (`20. 12.`) rather than after it (`12/20`).
    static func daysComeFirst(_ locale: Locale) -> Bool {
        let pattern = DateFormatter.dateFormat(fromTemplate: "dM", options: 0, locale: locale) ?? "d/M"
        guard let day = pattern.firstIndex(of: "d"), let month = pattern.firstIndex(of: "M") else { return true }
        return day < month
    }
}
