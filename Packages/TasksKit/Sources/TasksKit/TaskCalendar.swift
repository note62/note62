import Foundation

// Date arithmetic on `TaskDate` is pure proleptic Gregorian calendar math on day numbers. It uses neither
// `Calendar` nor `TimeZone`, so the result never depends on the machine, the time zone or Foundation's platform.

extension TaskDate {
    /// 0001-01-01, the first date the type can hold.
    static let earliest = TaskDate(year: 1, month: 1, day: 1) ?? TaskDate(dayNumber: 0)!
    /// 9999-12-31, the last date the type can hold.
    static let latest = TaskDate(year: 9999, month: 12, day: 31) ?? TaskDate(dayNumber: 0)!

    /// Days since 1970-01-01 (negative before it). Algorithm "days from civil" (H. Hinnant).
    var dayNumber: Int {
        let y = month <= 2 ? year - 1 : year
        let era = (y >= 0 ? y : y - 399) / 400
        let yearOfEra = y - era * 400
        let shifted = month > 2 ? month - 3 : month + 9
        let dayOfYear = (153 * shifted + 2) / 5 + day - 1
        let dayOfEra = yearOfEra * 365 + yearOfEra / 4 - yearOfEra / 100 + dayOfYear
        return era * 146_097 + dayOfEra - 719_468
    }

    /// The date `dayNumber` days after 1970-01-01, or nil outside the years 1...9999.
    init?(dayNumber: Int) {
        // Years 1...9999 span about +-3 million days; the guard keeps the arithmetic far from overflow.
        guard dayNumber > -4_000_000, dayNumber < 4_000_000 else { return nil }
        let z = dayNumber + 719_468
        let era = (z >= 0 ? z : z - 146_096) / 146_097
        let dayOfEra = z - era * 146_097
        let yearOfEra = (dayOfEra - dayOfEra / 1460 + dayOfEra / 36_524 - dayOfEra / 146_096) / 365
        let dayOfYear = dayOfEra - (365 * yearOfEra + yearOfEra / 4 - yearOfEra / 100)
        let shifted = (5 * dayOfYear + 2) / 153
        let day = dayOfYear - (153 * shifted + 2) / 5 + 1
        let month = shifted < 10 ? shifted + 3 : shifted - 9
        let year = yearOfEra + era * 400 + (month <= 2 ? 1 : 0)
        self.init(year: year, month: month, day: day)
    }

    /// The day of the week.
    public var weekday: TaskWeekday {
        // 1970-01-01 was a Thursday (index 3 when Monday is 0).
        let index = ((dayNumber + 3) % 7 + 7) % 7
        return TaskWeekday.allCases[index]
    }

    /// The date `days` days later (earlier for a negative number), or nil outside the years 1...9999.
    public func adding(days: Int) -> TaskDate? {
        let (sum, overflow) = dayNumber.addingReportingOverflow(days)
        return overflow ? nil : TaskDate(dayNumber: sum)
    }

    /// The date `months` months later (earlier for a negative number). The day of the month is kept; when the
    /// target month is shorter it becomes its last day (31 January + 1 month = 28 or 29 February). Returns nil
    /// outside the years 1...9999.
    public func adding(months: Int) -> TaskDate? {
        let (sum, overflow) = (year * 12 + month - 1).addingReportingOverflow(months)
        guard !overflow, sum >= 0 else { return nil }
        let newYear = sum / 12
        let newMonth = sum % 12 + 1
        guard (1...9999).contains(newYear) else { return nil }
        let newDay = min(day, TaskDate.daysInMonth(year: newYear, month: newMonth))
        return TaskDate(year: newYear, month: newMonth, day: newDay)
    }

    /// Number of days from `self` to `other` (negative when `other` is earlier).
    public func days(to other: TaskDate) -> Int {
        other.dayNumber - dayNumber
    }
}

extension TaskRecurrence {
    /// The first occurrence after `base` that is not before `floor`.
    ///
    /// - `every N day|week`: `base + k * N` days (a week is 7 days) with the smallest `k >= 1` that gives a date
    ///   `>= floor`. `base` is the original due date, so the series does not drift.
    /// - `every N month|year`: the same, counted in months (a year is 12 months) from `base` every time, not from
    ///   the previous result, so the day is never lost over several skipped months (`every month` from 31 January
    ///   with `floor` 31 March gives 31 March). A day that does not exist in the target month becomes the last
    ///   day of that month; 29 February in a non-leap year becomes 28 February.
    /// - `every mon,thu`: the first listed weekday after `base` that is not before `floor`.
    ///
    /// Returns nil for an invalid recurrence (`count < 1`, no weekday) and when the result would be outside the
    /// years 1...9999.
    public func nextOccurrence(after base: TaskDate, notBefore floor: TaskDate) -> TaskDate? {
        switch self {
        case .interval(let count, let unit):
            guard count >= 1 else { return nil }
            switch unit {
            case .day, .week:
                let (step, overflow) = count.multipliedReportingOverflow(by: unit == .week ? 7 : 1)
                guard !overflow else { return nil }
                let behind = base.days(to: floor)
                // ceiling division without `behind + step`, which could overflow
                let first = behind > 0 ? behind / step + (behind % step == 0 ? 0 : 1) : 1
                return search(from: max(1, first), floor: floor) { k in
                    let (offset, overflow) = k.multipliedReportingOverflow(by: step)
                    return overflow ? nil : base.adding(days: offset)
                }
            case .month, .year:
                let (step, overflow) = count.multipliedReportingOverflow(by: unit == .year ? 12 : 1)
                guard !overflow else { return nil }
                let behind = (floor.year * 12 + floor.month) - (base.year * 12 + base.month)
                // Two steps of slack: the clamped day can make a candidate land a month "early".
                let first = max(1, behind / step - 2)
                return search(from: first, floor: floor) { k in
                    let (months, overflow) = k.multipliedReportingOverflow(by: step)
                    return overflow ? nil : base.adding(months: months)
                }
            }
        case .weekdays(let days):
            guard !days.isEmpty, let dayAfter = base.adding(days: 1) else { return nil }
            let wanted = Set(days)
            var candidate = max(dayAfter, floor)
            for _ in 0..<7 {
                if wanted.contains(candidate.weekday) { return candidate }
                guard let next = candidate.adding(days: 1) else { return nil }
                candidate = next
            }
            return nil
        }
    }

    private func search(from start: Int, floor: TaskDate, _ candidate: (Int) -> TaskDate?) -> TaskDate? {
        var k = start
        // The start estimate is at most a few steps before the answer; the cap only guards against a bug.
        for _ in 0..<64 {
            guard let date = candidate(k) else { return nil }
            if date >= floor { return date }
            k += 1
        }
        return nil
    }
}
