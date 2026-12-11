import Foundation

/// `VTIMEZONE` generated from a `TimeZone`.
///
/// The component lists the daylight saving transitions as individual `STANDARD` / `DAYLIGHT` observances with
/// fixed onsets for the years the export needs, not as `RRULE`s. Reason: Foundation exposes transitions, not
/// rules, and inferring a rule ("last Sunday of March at 01:00 UTC") would be a guess that is wrong for zones
/// with irregular history. Explicit transitions are exactly what the system's time zone database says, they are
/// the same on every client, and they cost two short components per year. The range is the years of the exported
/// tasks plus the year before (so the offset in force at the start of the first year is known), at most 100 years.
/// Without a `TZNAME`, because abbreviations differ between platforms and the output has to be byte-identical.
enum ICalTimeZone {
    /// Identifiers that are written as UTC (`...Z`) and need no `VTIMEZONE`.
    static func isUTC(_ timeZone: TimeZone) -> Bool {
        ["UTC", "GMT", "Etc/UTC", "Etc/GMT", "Etc/Zulu", "Zulu", "Z", "UCT", "Etc/UCT"].contains(timeZone.identifier)
    }

    /// Writes the `VTIMEZONE` for `years` (clamped to 1900...9999 and 100 years).
    static func write(_ timeZone: TimeZone, years: ClosedRange<Int>, to writer: inout ICalWriter) {
        let first = min(max(1900, years.lowerBound - 1), 9999)
        let last = min(max(years.upperBound, first), min(9999, first + 99))
        writer.begin("VTIMEZONE")
        writer.add("TZID", ICalWriter.escapeText(timeZone.identifier))
        for onset in observances(timeZone, firstYear: first, lastYear: last) {
            let name = onset.daylight ? "DAYLIGHT" : "STANDARD"
            writer.begin(name)
            writer.add("DTSTART", ICalFormat.dateTime(unix: onset.localUnix))
            writer.add("TZOFFSETFROM", ICalFormat.offset(onset.offsetFrom))
            writer.add("TZOFFSETTO", ICalFormat.offset(onset.offsetTo))
            writer.end(name)
        }
        writer.end("VTIMEZONE")
    }

    struct Observance: Equatable {
        /// Local (wall clock) onset as seconds since 1970-01-01T00:00:00 without a zone.
        var localUnix: Int
        var offsetFrom: Int
        var offsetTo: Int
        var daylight: Bool
    }

    /// The observance in force at 1 January of `firstYear`, then every transition up to the end of `lastYear`.
    static func observances(_ timeZone: TimeZone, firstYear: Int, lastYear: Int) -> [Observance] {
        guard let startDay = TaskDate(year: firstYear, month: 1, day: 1)?.dayNumber else { return [] }
        let endUnix = (TaskDate(year: lastYear, month: 12, day: 31)?.dayNumber ?? startDay) * 86_400 + 86_400
        let startUnix = startDay * 86_400
        let startDate = Date(timeIntervalSince1970: TimeInterval(startUnix))
        let startOffset = timeZone.secondsFromGMT(for: startDate)
        var result = [
            Observance(
                localUnix: startUnix, offsetFrom: startOffset, offsetTo: startOffset,
                daylight: timeZone.isDaylightSavingTime(for: startDate))
        ]
        var cursor = startDate
        // Two transitions a year are usual; the cap only guards against a zone that reports transitions forever.
        for _ in 0..<(4 * (lastYear - firstYear + 2)) {
            guard let next = timeZone.nextDaylightSavingTimeTransition(after: cursor) else { break }
            let unix = Int(next.timeIntervalSince1970.rounded())
            guard unix > Int(cursor.timeIntervalSince1970), unix < endUnix else { break }
            let instant = Date(timeIntervalSince1970: TimeInterval(unix))
            cursor = instant
            let before = timeZone.secondsFromGMT(for: Date(timeIntervalSince1970: TimeInterval(unix - 1)))
            let after = timeZone.secondsFromGMT(for: instant)
            guard before != after else { continue }
            result.append(
                Observance(
                    localUnix: unix + before, offsetFrom: before, offsetTo: after,
                    daylight: timeZone.isDaylightSavingTime(for: instant)))
        }
        return result
    }

    /// The UTC instant (seconds since 1970) of a local wall clock time. A time that does not exist (spring
    /// forward) or exists twice (fall back) resolves to one of the two possible instants.
    static func utcUnix(localUnix: Int, in timeZone: TimeZone) -> Int {
        var utc = localUnix - timeZone.secondsFromGMT(for: Date(timeIntervalSince1970: TimeInterval(localUnix)))
        utc = localUnix - timeZone.secondsFromGMT(for: Date(timeIntervalSince1970: TimeInterval(utc)))
        return utc
    }
}

/// Value formats of RFC 5545, written by hand.
enum ICalFormat {
    static func date(_ date: TaskDate) -> String {
        pad(date.year, 4) + pad(date.month, 2) + pad(date.day, 2)
    }

    /// `YYYYMMDDTHHMMSS` for seconds since 1970 read as a wall clock (no zone suffix).
    static func dateTime(unix: Int) -> String {
        let days = floorDiv(unix, 86_400)
        let seconds = unix - days * 86_400
        guard let day = TaskDate(dayNumber: days) else { return "19700101T000000" }
        return date(day) + "T" + pad(seconds / 3600, 2) + pad(seconds % 3600 / 60, 2) + pad(seconds % 60, 2)
    }

    static func dateTime(_ date: TaskDate, _ time: TaskTime) -> String {
        self.date(date) + "T" + pad(time.hour, 2) + pad(time.minute, 2) + "00"
    }

    /// `+HHMM`, or `+HHMMSS` for an offset with seconds.
    static func offset(_ seconds: Int) -> String {
        let magnitude = abs(seconds)
        var text = (seconds < 0 ? "-" : "+") + pad(magnitude / 3600, 2) + pad(magnitude % 3600 / 60, 2)
        if magnitude % 60 != 0 { text += pad(magnitude % 60, 2) }
        return text
    }

    static func floorDiv(_ value: Int, _ divisor: Int) -> Int {
        let quotient = value / divisor
        return value % divisor < 0 ? quotient - 1 : quotient
    }
}
