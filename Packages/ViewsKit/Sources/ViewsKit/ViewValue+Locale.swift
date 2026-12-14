import Foundation
import TasksKit

// The values of a view as the person reads and types them (the locale: language, region, 12/24 hours). The value
// itself and what is written to the frontmatter stay as they were (`ViewDate.description`, `ViewValue.displayText`,
// ISO dates, numbers with a point): `displayText` is the stable text that sorting, filters and lane names use, the
// functions here are for the screen and for the field of a cell. The locale is a parameter, so tests do not depend on
// the machine.

extension ViewDate {
    /// The day in the form of the locale, with the time when there is one (`12/10/2026, 3:05 PM`,
    /// `10. 12. 2026 15:05`). Seconds are shown only when they are not zero.
    public func formatted(locale: Locale = .current) -> String {
        guard let noon = day.instant else { return description }
        let time: Date.FormatStyle.TimeStyle
        switch secondOfDay {
        case nil: time = .omitted
        case let seconds? where seconds % 60 == 0: time = .shortened
        default: time = .standard
        }
        let instant = noon.addingTimeInterval(TimeInterval((secondOfDay ?? 0) - 12 * 3600))
        return instant.formatted(Self.style(time, locale: locale))
    }

    private static func style(_ time: Date.FormatStyle.TimeStyle, locale: Locale) -> Date.FormatStyle {
        Date.FormatStyle(date: .numeric, time: time, locale: locale, calendar: gmtCalendar, timeZone: .gmt)
    }

    /// The date as the same style reads back what it wrote (the time before the date, a marker of the afternoon in
    /// any place, the words and the digits of the locale), or nil when the style does not write exactly `text`.
    private static func parseExactly(_ text: String, locale: Locale) -> ViewDate? {
        for time in [Date.FormatStyle.TimeStyle.omitted, .shortened, .standard] {
            guard let instant = TasksKit.parseExactly(text, style: style(time, locale: locale)) else { continue }
            let parts = gmtCalendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: instant)
            guard let year = parts.year, let month = parts.month, let dayOfMonth = parts.day,
                let day = TaskDate(year: year, month: month, day: dayOfMonth)
            else { continue }
            if time == .omitted { return ViewDate(day: day) }
            let seconds = (parts.hour ?? 0) * 3600 + (parts.minute ?? 0) * 60 + (parts.second ?? 0)
            return ViewDate(day: day, secondOfDay: seconds)
        }
        return nil
    }

    /// Reads a date typed by the person: the written form (`2026-12-10 09:30`), or the numbers of the locale
    /// (`10. 12. 2026 9:30`, `12/10/2026 9:30 AM`). Returns nil for anything else.
    public static func parse(localized text: String, locale: Locale = .current) -> ViewDate? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        // The locale first: its numeric form can look like the written one (`2026-10-12` is the 10th of December in
        // Kyrgyz), and what is shown must be read back as the day that is shown.
        if let exact = parseExactly(trimmed, locale: locale) { return exact }
        if let written = parse(trimmed) { return written }
        // The digits of any script as ASCII first (`٢٠٢٦/١٢/١٠`), so the runs are found in what the locale writes.
        let normalized = asciiDigits(trimmed)
        // The date is the first three runs of digits; what follows is the time.
        var runs = 0
        var inRun = false
        var dateEnd = normalized.endIndex
        for index in normalized.indices {
            let isDigit = normalized[index].isASCII && normalized[index].isNumber
            if inRun, !isDigit {
                inRun = false
                if runs == 3 {
                    dateEnd = index
                    break
                }
            } else if !inRun, isDigit {
                inRun = true
                runs += 1
            }
        }
        guard runs == 3, let day = TaskDate.parse(localized: String(normalized[..<dateEnd]), locale: locale) else {
            return nil
        }
        // What the locale writes after the date (a full stop `2026. 12. 10.`, a comma, `klo`, `um`, `à`) is skipped up
        // to the first digit; no digit left means a date without a time.
        let tail = normalized[dateEnd...]
        guard let timeStart = tail.firstIndex(where: { $0.isASCII && $0.isNumber }) else {
            // Only punctuation and spaces may follow a day alone: a word there is not a date (`24/12/2026 x`).
            return tail.allSatisfy({ $0.isPunctuation || $0.isWhitespace }) ? ViewDate(day: day) : nil
        }
        // The time may also come before the date (`15:05 10/12/2026`): the exact reading above found it when the
        // locale writes it so, here the digits left after the date are only a time written after it.
        let marker = tail[..<timeStart].trimmingCharacters(in: .punctuationCharacters.union(.whitespacesAndNewlines))
        var rest = String(tail[timeStart...])
        var seconds = 0
        if let range = rest.range(of: #"(?<=\d{1,2}[:.]\d{2})[:.]\d{2}"#, options: .regularExpression) {
            guard let value = Int(rest[rest.index(after: range.lowerBound)..<range.upperBound]), value < 60 else {
                return nil
            }
            seconds = value
            rest.removeSubrange(range)
        }
        // A 12-hour marker before the time (`오후 3:05`) belongs to it; a joining word (`klo`) does not.
        // The marker is also tried as the locale writes it, after the end of the date (`日 下午`) and with its signs
        // (`दोप॰`): the longest end of what follows the date that is a marker with the time.
        let lead = Array(tail[..<timeStart])
        let ends = lead.indices.map { String(lead[$0...]) }.filter { $0.contains(where: \.isLetter) }
        let marked = ends.lazy.compactMap { TaskTime.parse(localized: $0 + " " + rest, locale: locale) }.first
        let time =
            marker.isEmpty
            ? TaskTime.parse(localized: rest, locale: locale)
            : TaskTime.parse(localized: marker + " " + rest, locale: locale) ?? marked
                ?? TaskTime.parse(localized: rest, locale: locale)
        guard let time else { return nil }
        // A word that is not a marker was skipped (`klo`, `um`): it could have been the afternoon (`下午`), so only an
        // hour that cannot be taken for another one is read (what the locale itself writes is read exactly above).
        let skippedWord = marker.contains(where: \.isLetter) && !rest.contains(where: \.isLetter)
        let known = marked != nil || TaskTime.parse(localized: marker + " " + rest, locale: locale) != nil
        if skippedWord, !known, (1...12).contains(time.hour) { return nil }
        return ViewDate(day: day, secondOfDay: time.hour * 3600 + time.minute * 60 + seconds)
    }
}

extension ViewValue {
    /// The text of the value as the person reads it in a view: a date and a number in the form of the locale (the
    /// order of the day, the decimal separator, the grouping), a list joined by `, `. `displayText` is the same
    /// value in the form that is stored.
    public func localizedText(locale: Locale = .current) -> String {
        switch self {
        case .date(let date): date.formatted(locale: locale)
        case .number(let number): Self.format(number, locale: locale, grouping: true)
        case .list(let items):
            items.filter { !$0.isEmpty }.map { $0.localizedText(locale: locale) }.joined(separator: ", ")
        default: displayText
        }
    }

    /// The text that a cell offers for editing: like ``localizedText(locale:)``, a number without the grouping so
    /// that it is simple to change.
    public func editText(locale: Locale = .current) -> String {
        switch self {
        case .number(let number): Self.format(number, locale: locale, grouping: false)
        // A list is offered in the stored form: its parser splits at commas, so a decimal comma or a localized date
        // would come back as other items.
        case .list: displayText
        default: localizedText(locale: locale)
        }
    }

    private static func format(_ number: Double, locale: Locale, grouping: Bool) -> String {
        guard number.isFinite else { return String(number) }
        let base = FloatingPointFormatStyle<Double>.number.locale(locale)
        let fixed = base.precision(.fractionLength(0...15))
        // A number the fixed form rounds (more than 15 places, `0.0000000000000001`) keeps all its digits instead.
        let exact = parseNumber(localized: number.formatted(fixed.grouping(.never)), locale: locale) == number
        let style = exact ? fixed : base.precision(.significantDigits(1...17))
        return number.formatted(grouping ? style : style.grouping(.never))
    }

    /// Reads text typed in a cell as a value of `type`, in the form of the locale (`1 234,5`, `10. 12. 2026`) or in
    /// the stored form. Blank text is ``empty``; returns nil when the text is not a value of the type. The value
    /// is the same one that ``parse(_:as:)`` makes, so what is written does not depend on the locale.
    public static func parse(_ input: String, as type: ViewValueType, locale: Locale) -> ViewValue? {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return .empty }
        switch type {
        case .number: return parseNumber(localized: trimmed, locale: locale).map(ViewValue.number)
        case .date: return ViewDate.parse(localized: trimmed, locale: locale).map(ViewValue.date)
        default: return parse(input, as: type)
        }
    }

    /// A number typed with the separators of the locale. A separator that does not fit the grouping of the locale
    /// is read as the decimal one, so `1,5` is one and a half everywhere.
    static func parseNumber(localized text: String, locale: Locale) -> Double? {
        // What the formatter of the locale writes is read back by the same style first, but only when it writes
        // the same text from the value: a lenient reading must not turn `1,5` into fifteen.
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let base = FloatingPointFormatStyle<Double>.number.locale(locale)
        for style in [base, base.grouping(.never)] {
            let exact = style.precision(.fractionLength(0...15))
            guard let value = try? Double(trimmed, format: exact), value.isFinite else { continue }
            if squeezed(value.formatted(exact)) == squeezed(trimmed) { return value }
        }
        let spaces: Set<Character> = [" ", "\u{00A0}", "\u{202F}", "\u{2009}", "'", "\u{2019}"]
        let decimal = locale.decimalSeparator ?? "."
        let group = locale.groupingSeparator ?? ","
        // Digits of any script and the marks of direction, the Arabic separators (read as those of the locale) and
        // the Unicode minus, as a formatter of such a locale writes them.
        let plain = asciiDigits(text)
            .replacingOccurrences(of: "\u{066B}", with: decimal)
            .replacingOccurrences(of: "\u{066C}", with: group)
            .replacingOccurrences(of: "\u{2212}", with: "-")
        var body = plain.filter { !spaces.contains($0) }
        var sign = ""
        if let first = body.first, first == "-" || first == "+" {
            sign = String(first)
            body.removeFirst()
        }
        let isGrouped = group.first.map { !spaces.contains($0) } == true && body.contains(group)
        if isGrouped {
            let halves = body.components(separatedBy: decimal)
            let groups = halves[0].components(separatedBy: group)
            // Groups of three, or of two inside (`12,34,567`, the Indian grouping), the last one of three.
            let inner = groups.dropFirst().dropLast().allSatisfy { $0.count == 3 || $0.count == 2 }
            let lastOfThree = groups.count == 1 || groups.last?.count == 3
            if halves.count <= 2, (1...3).contains(groups[0].count), inner, lastOfThree {
                body = groups.joined() + (halves.count == 2 ? "." + halves[1] : "")
            }
        } else if decimal != ".", body.contains(decimal) {
            body = body.replacingOccurrences(of: decimal, with: ".")
        }
        return parseNumber(sign + body)
    }
}
