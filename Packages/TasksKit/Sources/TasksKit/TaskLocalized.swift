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
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        return Date.FormatStyle(date: date, time: .omitted, locale: locale, calendar: calendar, timeZone: .gmt)
    }

    /// Reads a day typed by the person: numbers in the order of the locale (`10. 12. 2026`, `12/10/2026`), or the
    /// written form `2026-12-10`. Returns nil when it is not a day that exists.
    public static func parse(localized text: String, locale: Locale = .current) -> TaskDate? {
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
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        let instant = Date(timeIntervalSince1970: TimeInterval(hour * 3600 + minute * 60))
        return instant.formatted(
            Date.FormatStyle(date: .omitted, time: .shortened, locale: locale, calendar: calendar, timeZone: .gmt))
    }

    /// Reads a time typed by the person: `9`, `09`, `9:30`, `09:30`, `0930`, `9.30`, and with the 12-hour clock
    /// `9:30 pm`, `9 AM` (the marker of the locale, or `am` / `pm`, after the time or before it). Returns nil when
    /// it is not a time.
    public static func parse(localized text: String, locale: Locale = .current) -> TaskTime? {
        var body = asciiDigits(text).replacingOccurrences(of: "\u{202F}", with: " ")
            .replacingOccurrences(of: "\u{00A0}", with: " ")
        body = body.trimmingCharacters(in: .whitespaces)
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = locale
        let markers: [(String, Bool)] = [
            (calendar.amSymbol, false), (calendar.pmSymbol, true), ("a.m.", false), ("p.m.", true), ("am", false),
            ("pm", true),
        ].sorted { $0.0.count > $1.0.count }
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
            body = body.trimmingCharacters(in: .whitespaces)
            break
        }
        body = body.replacingOccurrences(of: ".", with: ":")
        guard let parsed = clock(body) else { return nil }
        guard let isPM else { return TaskTime(hour: parsed.hour, minute: parsed.minute) }
        guard (1...12).contains(parsed.hour) else { return nil }
        return TaskTime(hour: parsed.hour % 12 + (isPM ? 12 : 0), minute: parsed.minute)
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
