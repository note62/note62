import Foundation

// Dates and times of tasks as the person reads and types them (the locale: language, region, 12/24 hours). What is
// written in a note stays `YYYY-MM-DD` and `HH:MM` (`TaskDate.description`, `TaskTime.description`); the functions
// here only show a value and read what was typed. The locale is a parameter so that tests do not depend on the
// machine.

extension TaskDate {
    /// The day at noon UTC, for formatting with a style whose time zone is UTC (it is never off by a day).
    public var instant: Date? {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        return calendar.date(from: DateComponents(year: year, month: month, day: day, hour: 12))
    }

    /// The day as numbers in the order and with the separators of the locale (`12/10/2026`, `10/12/2026`,
    /// `10. 12. 2026`).
    public func numericText(locale: Locale = .current) -> String {
        guard let instant else { return description }
        return instant.formatted(Self.style(.numeric, locale: locale))
    }

    /// The day with the name of the weekday and of the month (`Thursday, December 10, 2026`), for VoiceOver.
    public func fullText(locale: Locale = .current) -> String {
        guard let instant else { return description }
        return instant.formatted(Self.style(.complete, locale: locale))
    }

    private static func style(_ date: Date.FormatStyle.DateStyle, locale: Locale) -> Date.FormatStyle {
        Date.FormatStyle(date: date, time: .omitted, locale: locale, calendar: gmtCalendar, timeZone: .gmt)
    }

    /// Reads a day typed by the person: numbers in the order of the locale (`10. 12. 2026`, `12/10/2026`), or the
    /// written form `2026-12-10`. Returns nil when it is not a day that exists.
    public static func parse(localized text: String, locale: Locale = .current) -> TaskDate? {
        // What the formatter of the locale writes is read back by the same style first.
        if let instant = parseExactly(text, style: style(.numeric, locale: locale)) {
            let parts = gmtCalendar.dateComponents([.year, .month, .day], from: instant)
            let exact = TaskDate(year: parts.year ?? 0, month: parts.month ?? 0, day: parts.day ?? 0)
            if let exact { return exact }
        }
        let runs = asciiDigits(text).split(whereSeparator: { !($0.isASCII && $0.isNumber) })
        guard runs.count == 3, runs.allSatisfy({ $0.count <= 4 }) else { return nil }
        let order = runs[0].count == 4 ? [DatePart.year, .month, .day] : DatePart.order(of: locale)
        var values: [DatePart: Int] = [:]
        for (part, run) in zip(order, runs) {
            // A year has four digits: `10. 12. 26` is not a day.
            if part == .year, run.count != 4 { return nil }
            values[part] = Int(run)
        }
        guard let year = values[.year], let month = values[.month], let day = values[.day] else { return nil }
        return TaskDate(year: year, month: month, day: day)
    }

    private enum DatePart {
        case year, month, day

        /// The order of the numbers of a numeric date in the locale, read from a known day.
        static func order(of locale: Locale) -> [DatePart] {
            guard let sample = TaskDate(year: 2031, month: 4, day: 5)?.numericText(locale: locale) else {
                return [.year, .month, .day]
            }
            let runs = asciiDigits(sample).split(whereSeparator: { !($0.isASCII && $0.isNumber) }).compactMap {
                Int($0)
            }
            let parts = runs.compactMap { value -> DatePart? in
                switch value {
                case 2031: .year
                case 4: .month
                case 5: .day
                default: nil
                }
            }
            return Set(parts).count == 3 ? parts : [.year, .month, .day]
        }
    }
}

extension TaskTime {
    /// The time as the locale writes it, with its 12 or 24 hours (`9:30 AM`, `09:30`, `9:30`).
    public func formatted(locale: Locale = .current) -> String {
        Date(timeIntervalSince1970: TimeInterval(hour * 3600 + minute * 60)).formatted(Self.style(locale: locale))
    }

    private static func style(locale: Locale) -> Date.FormatStyle {
        Date.FormatStyle(date: .omitted, time: .shortened, locale: locale, calendar: gmtCalendar, timeZone: .gmt)
    }

    /// Reads a time typed by the person: `9`, `09`, `9:30`, `09:30`, `0930`, `9.30`, and with the 12-hour clock
    /// `9:30 pm`, `9 AM` (the marker of the locale, or `am` / `pm`, after the time or before it). Returns nil when
    /// it is not a time.
    public static func parse(localized text: String, locale: Locale = .current) -> TaskTime? {
        // What the formatter of the locale writes is read back by the same style first.
        if let instant = parseExactly(text, style: style(locale: locale)) {
            let parts = gmtCalendar.dateComponents([.hour, .minute], from: instant)
            if let hour = parts.hour, let minute = parts.minute, let exact = TaskTime(hour: hour, minute: minute) {
                return exact
            }
        }
        // The spaces of any kind (no-break, narrow) are not told apart, neither in the text nor in the markers.
        var body = squeezed(text)
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = locale
        let markers: [(String, Bool)] = (
            [
                (squeezed(calendar.amSymbol), false), (squeezed(calendar.pmSymbol), true), ("a.m.", false),
                ("p.m.", true), ("am", false), ("pm", true),
            ] + dayPeriodMarkers(locale: locale)
        ).sorted { $0.0.count > $1.0.count }
        var isPM: Bool?
        for (marker, afternoon) in markers where !marker.isEmpty {
            let lower = body.lowercased()
            let needle = marker.lowercased()
            if lower.hasSuffix(needle) {
                body = String(body.dropLast(needle.count))
            } else if lower.hasPrefix(needle) {
                body = String(body.dropFirst(needle.count))
            } else {
                continue
            }
            isPM = afternoon
            break
        }
        // Text left over that is not a clock (a marker that is not known) is refused: dropping it could change the hour.
        body = body.replacingOccurrences(of: ".", with: ":")
        guard let parsed = clock(body) else { return nil }
        guard let isPM else { return TaskTime(hour: parsed.hour, minute: parsed.minute) }
        guard (1...12).contains(parsed.hour) else { return nil }
        return TaskTime(hour: parsed.hour % 12 + (isPM ? 12 : 0), minute: parsed.minute)
    }

    /// The words the locale writes next to the time for the parts of the day (`noon`, `中午`, `दोप॰`), found by
    /// formatting known hours and keeping what is not the number; true for the afternoon.
    private static func dayPeriodMarkers(locale: Locale) -> [(String, Bool)] {
        [(0, false), (9, false), (12, true), (15, true), (21, true)].compactMap { hour, afternoon in
            guard let time = TaskTime(hour: hour, minute: 0) else { return nil }
            let word = squeezed(time.formatted(locale: locale)).filter { !($0.isASCII && $0.isNumber) && $0 != ":" }
            return word.isEmpty ? nil : (word, afternoon)
        }
    }

    private static func clock(_ body: String) -> (hour: Int, minute: Int)? {
        guard !body.isEmpty, body.allSatisfy({ $0.isASCII && ($0.isNumber || $0 == ":") }) else { return nil }
        if let colon = body.firstIndex(of: ":") {
            let hour = body[..<colon]
            let minute = body[body.index(after: colon)...]
            guard (1...2).contains(hour.count), minute.count == 2, let hours = Int(hour), let minutes = Int(minute)
            else { return nil }
            return (hours, minutes)
        }
        switch body.count {
        case 1, 2: return Int(body).map { ($0, 0) }
        case 4: return (Int(body.prefix(2)) ?? -1, Int(body.suffix(2)) ?? -1)
        default: return nil
        }
    }
}

/// `text` with the decimal digits of any script (`٣:٠٥`, what a formatter writes in such a locale) as ASCII digits, and
/// without the marks of direction around them, so the parsers read what the formatters write.
public func asciiDigits(_ text: String) -> String {
    var result = String.UnicodeScalarView()
    for scalar in text.unicodeScalars {
        if scalar.properties.generalCategory == .format { continue }
        if !scalar.isASCII, scalar.properties.numericType == .decimal, let value = scalar.properties.numericValue {
            result.append(Unicode.Scalar(UInt8(48 + Int(value))))
        } else {
            result.append(scalar)
        }
    }
    return String(result)
}

public let gmtCalendar: Calendar = {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = .gmt
    return calendar
}()

/// `text` as ASCII digits, lower case, without any space (no-break, narrow, thin) and marks of direction, so two
/// writings of the same value compare equal.
public func squeezed(_ text: String) -> String {
    asciiDigits(text).lowercased().filter { !$0.isWhitespace }
}

/// Reads `text` with the parse strategy of the same `style` that wrote it (the same locale, calendar and time zone),
/// and accepts the result only when the style writes exactly `text` from it (spaces and the script of digits aside).
/// A lenient parser may read other text as some value; this never returns a value other than the one shown.
public func parseExactly(_ text: String, style: Date.FormatStyle) -> Date? {
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty, let date = try? Date(trimmed, strategy: style.parseStrategy) else { return nil }
    return squeezed(date.formatted(style)) == squeezed(trimmed) ? date : nil
}
