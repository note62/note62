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
    /// Phrases that start "in N days": `in`, `za`, `dentro de`.
    let inWords: Set<[String]>
    /// Words for a unit after the number, with the number of days one unit has (`days` 1, `weeks` 7).
    let units: [String: Int]
    /// Words in front of a day that belong to it and are replaced with it (`on friday`, `v pátek`).
    let prefixes: Set<String>
    /// Words for "next" in front of a day of the week (`příští pátek`, `next Friday`): the day in the next week.
    let nextWords: Set<String>
    /// Phrases for "next" behind a day of the week (`vendredi prochain`, `el viernes que viene`).
    var nextPhrases: Set<[String]> = []
    /// Words in front of a day that belong to it only with "next" (`le lundi prochain`; `le lundi` is a repeat).
    var nextPrefixes: Set<String> = []
    /// What may join the words of one phrase besides a space (`après-demain`, `aujourd'hui`).
    var joiners: Set<Character> = []
    /// Words that make a repeat of the day behind them, not a date (`jeden Montag`, `cada lunes`).
    var notAfter: Set<String> = []
    /// Words in front of a day of the week that make a range of it (`de lunes a viernes`).
    var rangeWords: Set<String> = []
    /// Phrases that make the day in front of them another one (`lunes pasado`, `Viernes Santo`, `lundi en huit`).
    var notBefore: Set<[String]> = []
    /// Phrases that are no date although their first or second word alone is (`am Morgen`, `la mañana`: the morning).
    var notDates: Set<[String]> = []
    /// The months as they stand in a date. A day of the week with a date in words behind it is left alone, because
    /// such a date is not read (`Freitag, 15. Januar`, `Friday, January 15`).
    let months: Set<String>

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
    /// The tables of the languages of the app (`TextLanguage.allCases` in VaultKit).
    public static let tables: [NaturalDueTable] = [czech, english, german, spanish, french]
    /// The tables of languages that are not switched on yet (docs/24); nothing reads them.
    static let prepared: [NaturalDueTable] = []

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
        inWords: [["za"]],
        units: ["den": 1, "dny": 1, "dni": 1, "tyden": 7, "tydny": 7, "tydnu": 7],
        prefixes: ["v", "ve", "na"],
        nextWords: ["pristi", "pristiho", "pristimu"],
        months: [
            "ledna", "unora", "brezna", "dubna", "kvetna", "cervna", "cervence", "srpna", "zari", "rijna", "listopadu",
            "prosince",
        ])

    static let english = NaturalDueTable(
        language: "en",
        offsets: [
            ["today"]: 0, ["tomorrow"]: 1, ["next", "week"]: 7, ["in", "a", "week"]: 7,
        ],
        weekdays: [
            "monday": .mon, "tuesday": .tue, "wednesday": .wed, "thursday": .thu, "friday": .fri,
            "saturday": .sat, "sunday": .sun,
        ],
        inWords: [["in"]],
        units: ["day": 1, "days": 1, "week": 7, "weeks": 7],
        prefixes: ["on"],
        nextWords: ["next"],
        months: [
            "january", "february", "march", "april", "may", "june", "july", "august", "september", "october",
            "november", "december", "jan", "feb", "mar", "apr", "jun", "jul", "aug", "sep", "sept", "oct", "nov", "dec",
        ])

    static let german = NaturalDueTable(
        language: "de",
        offsets: [
            ["heute"]: 0, ["morgen"]: 1, ["ubermorgen"]: 2, ["in", "einem", "tag"]: 1,
            ["nachste", "woche"]: 7, ["kommende", "woche"]: 7, ["in", "einer", "woche"]: 7,
            ["nachster", "woche"]: 7, ["kommender", "woche"]: 7, ["in", "der", "nachsten", "woche"]: 7,
            ["in", "der", "kommenden", "woche"]: 7,
            // Umlauts typed as two letters.
            ["uebermorgen"]: 2, ["naechste", "woche"]: 7, ["naechster", "woche"]: 7,
            ["in", "der", "naechsten", "woche"]: 7,
        ],
        weekdays: [
            "montag": .mon, "dienstag": .tue, "mittwoch": .wed, "donnerstag": .thu, "freitag": .fri,
            "samstag": .sat, "sonnabend": .sat, "sonntag": .sun,
        ],
        inWords: [["in"]],
        units: ["tag": 1, "tage": 1, "tagen": 1, "woche": 7, "wochen": 7],
        prefixes: ["am", "diesen", "dieser"],
        // Not `kommenden`: that is the nearest day.
        nextWords: [
            "nachste", "nachsten", "nachster", "nachstem", "naechste", "naechsten", "naechster", "naechstem",
        ],
        notAfter: [
            "jeden", "jeder", "jedem", "letzten", "letzter", "vergangenen", "vorigen", "ersten", "zweiten", "dritten",
            "vierten",
        ],
        notDates: [
            ["am", "morgen"], ["guten", "morgen"], ["der", "morgen"], ["den", "morgen"], ["diesen", "morgen"],
            ["einen", "morgen"], ["nachsten", "morgen"], ["naechsten", "morgen"], ["fruhen", "morgen"],
            ["spaten", "morgen"], ["gegen", "morgen"], ["schonen", "morgen"],
        ],
        months: [
            "januar", "februar", "marz", "maerz", "april", "mai", "juni", "juli", "august", "september", "oktober",
            "november", "dezember",
        ])

    static let spanish = NaturalDueTable(
        language: "es",
        offsets: [
            ["hoy"]: 0, ["manana"]: 1, ["pasado", "manana"]: 2,
            ["proxima", "semana"]: 7, ["la", "proxima", "semana"]: 7, ["semana", "proxima"]: 7,
            ["la", "semana", "proxima"]: 7, ["semana", "que", "viene"]: 7,
            ["la", "semana", "que", "viene"]: 7, ["en", "una", "semana"]: 7, ["dentro", "de", "una", "semana"]: 7,
            ["en", "un", "dia"]: 1, ["dentro", "de", "un", "dia"]: 1,
        ],
        weekdays: [
            "lunes": .mon, "martes": .tue, "miercoles": .wed, "jueves": .thu, "viernes": .fri, "sabado": .sat,
            "domingo": .sun,
        ],
        inWords: [["en"], ["dentro", "de"]],
        units: ["dia": 1, "dias": 1, "semana": 7, "semanas": 7],
        prefixes: ["el", "este"],
        nextWords: ["proximo"],
        nextPhrases: [["proximo"], ["que", "viene"]],
        notAfter: ["cada", "los", "pasado"],
        rangeWords: ["de", "a"],
        notBefore: [["pasado"], ["santo"]],
        notDates: [
            ["la", "manana"], ["esta", "manana"], ["una", "manana"], ["media", "manana"], ["santo", "domingo"],
            ["viernes", "negro"],
        ],
        months: [
            "enero", "febrero", "marzo", "abril", "mayo", "junio", "julio", "agosto", "septiembre", "octubre",
            "noviembre", "diciembre",
        ])

    static let french = NaturalDueTable(
        language: "fr",
        offsets: [
            ["aujourd", "hui"]: 0, ["demain"]: 1, ["apres", "demain"]: 2,
            ["semaine", "prochaine"]: 7, ["la", "semaine", "prochaine"]: 7, ["dans", "une", "semaine"]: 7,
            ["dans", "un", "jour"]: 1, ["dans", "deux", "jours"]: 2, ["dans", "deux", "semaines"]: 14,
            // Said of one week and of two.
            ["dans", "huit", "jours"]: 7, ["dans", "quinze", "jours"]: 14,
            ["aujourdhui"]: 0, ["auj"]: 0, ["ajd"]: 0,
        ],
        weekdays: [
            "lundi": .mon, "mardi": .tue, "mercredi": .wed, "jeudi": .thu, "vendredi": .fri, "samedi": .sat,
            "dimanche": .sun,
        ],
        inWords: [["dans"], ["d", "ici"], ["sous"]],
        units: ["jour": 1, "jours": 1, "semaine": 7, "semaines": 7],
        prefixes: ["ce"],
        nextWords: ["prochain"],
        nextPhrases: [["prochain"]],
        nextPrefixes: ["le"],
        joiners: ["-", "'", "\u{2019}"],
        // `le lundi` is every Monday, `du lundi au vendredi` a range.
        notAfter: ["chaque", "le", "un", "du", "au"],
        notBefore: [["dernier"], ["saint"], ["en", "huit"], ["en", "quinze"]],
        notDates: [
            ["mardi", "gras"], ["mercredi", "des", "cendres"], ["dimanche", "des", "rameaux"], ["de", "demain"],
        ],
        months: [
            "janvier", "fevrier", "mars", "avril", "mai", "juin", "juillet", "aout", "septembre", "octobre", "novembre",
            "decembre",
        ])

    // MARK: Finding

    /// The first relative date in `text`, or `nil`. Code spans, `#tags`, `@tokens` and links are left alone.
    public static func find(in text: String, today: TaskDate, locale: Locale = .current) -> NaturalDueMatch? {
        find(in: text, today: today, locale: locale, table: table(for: locale))
    }

    static func find(
        in text: String, today: TaskDate, locale: Locale, table: NaturalDueTable
    ) -> NaturalDueMatch? {
        let words = Self.words(in: text)
        let protected = protectedRanges(in: text)
        // Only a date that can be the result counts, not the number in the name of a file (`Friday 1/15-report.pdf`).
        let numeric = numericMatches(in: text, today: today, locale: locale, protected: protected)
            .filter { hasBoundaries($0, in: text) && isSafe($0, in: text) }
        var candidates = numeric
        for index in words.indices {
            guard let found = match(words, at: index, table: table, today: today, text: (text, protected)) else {
                continue
            }
            if !isDayOfDate(found, word: words[index].folded, numeric: numeric, table: table, in: text) {
                candidates.append(found)
            }
        }
        candidates.sort { $0.range.lowerBound < $1.range.lowerBound }
        return candidates.first { hasBoundaries($0, in: text) && isSafe($0, in: text) }
    }

    /// Whether the match is a day of the week with its date behind it (`vendredi 15/01`, `Freitag, 15. Januar`).
    private static func isDayOfDate(
        _ found: NaturalDueMatch, word: String, numeric: [NaturalDueMatch], table: NaturalDueTable, in text: String
    ) -> Bool {
        guard table.weekdays[word] != nil else { return false }
        let rest = text[found.range.upperBound...]
        guard let start = rest.firstIndex(where: { !$0.isWhitespace && $0 != "," }), start > rest.startIndex else {
            return false
        }
        if numeric.contains(where: { $0.range.lowerBound == start }) { return true }
        let date = rest[start...].prefix(40).folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil)
        let months = table.months.sorted().joined(separator: "|")
        return date.range(
            of: #"^((den |dem |the )?\d{1,2}(\.|er|st|nd|rd|th)? ?(de |of )?("# + months + #")\b|("# + months
                + #")\.? \d)"#, options: .regularExpression) != nil
    }

    /// Whether the match stands alone: not glued to an address, a file name or an identifier (`tomorrow@a.cz`,
    /// `tomorrow_notes.md`). Only white space, the ends of the text and ordinary punctuation may touch it.
    private static func hasBoundaries(_ found: NaturalDueMatch, in text: String) -> Bool {
        if let last = text[..<found.range.lowerBound].last, !(last.isWhitespace || "([{\"'".contains(last)) {
            return false
        }
        // An apostrophe inside a word is no quotation mark (`l'agenda d'aujourd'hui`).
        let before = text[..<found.range.lowerBound]
        if before.last == "'", before.dropLast().last?.isLetter == true { return false }
        let rest = text[found.range.upperBound...]
        guard let next = rest.first else { return true }
        if next.isWhitespace || ",;:!?)]}\"'".contains(next) { return true }
        // A full stop ends a sentence only when white space or the end follows it (`tomorrow.md` is a file).
        guard next == "." else { return false }
        return rest.dropFirst().first?.isWhitespace ?? true
    }

    /// The text with the first relative date replaced by its token, and that date; `nil` when there is none.
    public static func replacing(
        in text: String, today: TaskDate, locale: Locale = .current
    ) -> (text: String, date: TaskDate)? {
        guard let found = find(in: text, today: today, locale: locale) else { return nil }
        return (rewrite(text, found), found.date)
    }

    /// The text with the match replaced by `@YYYY-MM-DD`. The grammar takes a token only after a space (or at the
    /// start) and before a space (or the end): a space is added where the text has punctuation instead.
    private static func rewrite(_ text: String, _ found: NaturalDueMatch) -> String {
        var result = text
        let before = text[..<found.range.lowerBound].last.map { $0.isWhitespace ? "" : " " } ?? ""
        let after = text[found.range.upperBound...].first.map { $0.isWhitespace ? "" : " " } ?? ""
        result.replaceSubrange(found.range, with: before + "@\(found.date)" + after)
        return result
    }

    /// Whether the rewritten line has the date as its due date and keeps the repeat, priority and tags it had.
    private static func isSafe(_ found: NaturalDueMatch, in text: String) -> Bool {
        let bullet = "- [ ] "
        guard let after = TaskItem.parse(line: bullet + rewrite(text, found)), after.due?.date == found.date else {
            return false
        }
        guard let before = TaskItem.parse(line: bullet + text) else { return true }
        return before.recurrence == after.recurrence && before.priority == after.priority
            && before.tags == after.tags
    }

    /// Ranges where words are not dates: code spans, links, URLs.
    private static func protectedRanges(in text: String) -> [Range<String.Index>] {
        let patterns = [#"(`+)[\s\S]*?\1"#, #"\]\([^)]*\)"#, #"<[^>\s]*>"#, #"[A-Za-z][A-Za-z0-9+.-]*://\S*"#]
        let whole = NSRange(text.startIndex..., in: text)
        return patterns.compactMap { try? NSRegularExpression(pattern: $0) }.flatMap { regex in
            regex.matches(in: text, range: whole).compactMap { Range($0.range, in: text) }
        }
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

    /// Whether the words `from..<to` follow each other with only one space or one of `joiners` between them.
    private static func adjacent(
        _ words: [Word], _ from: Int, _ to: Int, in text: String, joiners: Set<Character> = []
    ) -> Bool {
        guard from + 1 < to else { return true }
        return (from..<(to - 1)).allSatisfy { i in
            let between = text[words[i].range.upperBound..<words[i + 1].range.lowerBound]
            return between == " " || (between.count == 1 && joiners.contains(between[between.startIndex]))
        }
    }

    private static func match(
        _ words: [Word], at start: Int, table: NaturalDueTable, today: TaskDate, text: (String, [Range<String.Index>])
    ) -> NaturalDueMatch? {
        let (text, protected) = text
        guard isPlain(words[start].range.lowerBound, in: text, protected: protected) else { return nil }
        let inNextWeek = nextWeek(words, at: start, table: table, today: today, in: text)
        // A word for "next" in a tag or a name (`#next Friday`) does not count.
        let standsAlone = inNextWeek.map {
            isPlain($0.found.range.lowerBound, in: text, protected: protected) && hasBoundaries($0.found, in: text)
        }
        if let inNextWeek, standsAlone == true { return inNextWeek.isOrdinary ? nil : inNextWeek.found }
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
        // `in 3 days`, `za 2 tydny`, `dentro de 3 dias`
        for phrase in table.inWords where date == nil && rest.starts(with: phrase) && rest.count >= phrase.count + 2 {
            let (number, unit) = (rest[phrase.count], rest[phrase.count + 1])
            if let count = Int(number), (1...999).contains(count), let days = table.units[unit] {
                length = phrase.count + 2
                date = today.adding(days: count * days)
            }
        }
        guard let date, adjacent(words, start, start + length, in: text, joiners: table.joiners),
            !isOrdinary(words, start, length, table, in: text)
        else { return nil }
        var first = start
        // The word in front (`v pátek`) is part of the date: the token replaces both.
        if start > 0, table.prefixes.contains(words[start - 1].folded) {
            if adjacent(words, start - 1, start + 1, in: text) { first = start - 1 }
        }
        return NaturalDueMatch(
            range: words[first].range.lowerBound..<words[start + length - 1].range.upperBound, date: date)
    }

    /// The day of the week at `start` with the word for "next" beside it (`on next Friday`, `le lundi prochain`): that
    /// day in the week after the one of `today`. `isOrdinary` says that the words around make it no date.
    private static func nextWeek(
        _ words: [Word], at start: Int, table: NaturalDueTable, today: TaskDate, in text: String
    ) -> (found: NaturalDueMatch, isOrdinary: Bool)? {
        guard let weekday = table.weekdays[words[start].folded], let monday = next(.mon, after: today),
            let date = weekday == .mon ? monday : next(weekday, after: monday)
        else { return nil }
        var (first, end) = (start, start + 1)
        if start > 0, table.nextWords.contains(words[start - 1].folded), adjacent(words, start - 1, end, in: text) {
            first = start - 1
        } else if let phrase = table.nextPhrases.first(where: {
            words[end...].map(\.folded).starts(with: $0) && adjacent(words, start, end + $0.count, in: text)
        }) {
            end += phrase.count
        } else {
            return nil
        }
        var isOrdinary = false
        if first > 0, adjacent(words, first - 1, first + 1, in: text) {
            let before = words[first - 1].folded
            if table.prefixes.contains(before) || table.nextPrefixes.contains(before) {
                first -= 1
            } else {
                // `de lunes a viernes próximo` is a range.
                isOrdinary = table.notAfter.contains(before) || (first == start && table.rangeWords.contains(before))
            }
        }
        // `el próximo Viernes Santo`
        isOrdinary = isOrdinary || Self.isOrdinary(words, start, 1, table, in: text, looksBefore: false)
        let range = words[first].range.lowerBound..<words[end - 1].range.upperBound
        return (NaturalDueMatch(range: range, date: date), isOrdinary)
    }

    /// Whether one word that names a day means something else beside its neighbours (`am Morgen`, `cada lunes`).
    private static func isOrdinary(
        _ words: [Word], _ start: Int, _ length: Int, _ table: NaturalDueTable, in text: String,
        looksBefore: Bool = true
    ) -> Bool {
        guard length == 1 else { return false }
        func reads(_ phrase: [String], at index: Int) -> Bool {
            index >= 0 && words[index...].map(\.folded).starts(with: phrase)
                && adjacent(words, index, index + phrase.count, in: text)
        }
        if table.notDates.contains(where: { reads($0, at: start) || reads($0, at: start - 1) }) { return true }
        let word = words[start].folded
        if table.notBefore.contains(where: { reads([word] + $0, at: start) }) { return true }
        guard looksBefore, start > 0, adjacent(words, start - 1, start + 1, in: text) else { return false }
        let before = words[start - 1].folded
        return table.notAfter.contains(before)
            || (table.weekdays[word] != nil && table.rangeWords.contains(before))
    }

    /// Whether a word at `index` is plain text: not behind `#` or `@`, not in a code span or a link target.
    private static func isPlain(_ index: String.Index, in text: String, protected: [Range<String.Index>]) -> Bool {
        if index > text.startIndex {
            let before = text[text.index(before: index)]
            if "#@/\\_-:".contains(before) { return false }
        }
        return !protected.contains { $0.contains(index) }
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
    private static func numericMatches(
        in text: String, today: TaskDate, locale: Locale, protected: [Range<String.Index>]
    ) -> [NaturalDueMatch] {
        var result: [NaturalDueMatch] = []
        let dayFirst = daysComeFirst(locale)
        let pattern = #"(?<![\d./])(\d{1,2})\s*([./])\s*(\d{1,2})(?:\s*[./]\s*(\d{4})|(\.))?(?![\d/])"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        let whole = NSRange(text.startIndex..., in: text)
        for found in regex.matches(in: text, range: whole) {
            guard let range = Range(found.range, in: text),
                isPlain(range.lowerBound, in: text, protected: protected)
            else { continue }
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
            if let date { result.append(NaturalDueMatch(range: range, date: date)) }
        }
        return result
    }

    /// Whether the locale writes the day before the month (`20. 12.`) rather than after it (`12/20`).
    static func daysComeFirst(_ locale: Locale) -> Bool {
        let pattern = DateFormatter.dateFormat(fromTemplate: "dM", options: 0, locale: locale) ?? "d/M"
        guard let day = pattern.firstIndex(of: "d"), let month = pattern.firstIndex(of: "M") else { return true }
        return day < month
    }
}
