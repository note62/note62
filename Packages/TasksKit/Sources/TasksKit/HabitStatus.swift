import Foundation

// Everything here counts in `TaskDate`, a day without a time zone. "Today" comes from the caller
// (`TaskDate(now, in: calendar.timeZone)`), so midnight and daylight saving cannot shift a day.

/// How a habit stands on a day (#1052).
public enum HabitState: Sendable, Hashable {
    /// The goal of the period is met.
    case done
    /// Checked today, the goal is not met yet.
    case doneToday
    /// There is still time.
    case open
    /// The missing days equal the days left including today: today cannot be skipped.
    case urgent
    /// The goal cannot be met in this period any more.
    case missed
    /// The goal cannot be read.
    case unreadableGoal
}

/// The days of the current period: "1 of 3".
public struct HabitProgress: Sendable, Hashable {
    public let done: Int
    public let target: Int
}

public struct HabitStatus: Sendable, Hashable {
    public let state: HabitState
    /// Nil for an unreadable goal and on a day that is not one of the chosen days.
    public let progress: HabitProgress?
    public let isCheckedToday: Bool
    /// The habit can be done for its goal today.
    public let isPlannedToday: Bool

    public init(goal: HabitGoal, days: Set<TaskDate>, today: TaskDate) {
        let checked = days.contains(today)
        isCheckedToday = checked
        guard let period = goal.period(containing: today) else {
            state = goal.isReadable ? (checked ? .done : .open) : .unreadableGoal
            progress = nil
            isPlannedToday = false
            return
        }
        isPlannedToday = true
        let done = days.count { $0 >= period.start && $0 <= today }
        progress = HabitProgress(done: done, target: period.target)
        let missing = period.target - done
        let left = today.days(to: period.end) + 1
        state =
            if missing <= 0 {
                .done
            } else if checked {
                .doneToday
            } else if missing > left {
                .missed
            } else {
                missing == left ? .urgent : .open
            }
    }

    /// The habits below the tasks of Today: planned, not checked today and not done; urgent, open, then missed.
    /// Habits of the same state keep the order they came in.
    public static func today<Habit>(_ habits: [Habit], status: (Habit) -> HabitStatus) -> [Habit] {
        let shown = habits.map { (habit: $0, status: status($0)) }
            .filter { $0.status.isPlannedToday && !$0.status.isCheckedToday }
        return [HabitState.urgent, .open, .missed].flatMap { state in
            shown.filter { $0.status.state == state }.map(\.habit)
        }
    }
}

/// What statistics count.
public enum HabitUnit: Sendable, Hashable {
    case days, weeks, months
}

/// Statistics of a record under one goal, the present one: the whole history counts by it. Counting starts with the period of the first recorded day; that first
/// period counts only when it was met, so a habit started late in a week does not begin with a failure.
public struct HabitStatistics: Sendable, Hashable {
    public let unit: HabitUnit
    /// Met periods in a row, up to now. The running period adds to it when met and never breaks it.
    public let inARow: Int
    public let met: Int
    public let finished: Int
    /// Recorded days up to today.
    public let total: Int

    public init(goal: HabitGoal, days: Set<TaskDate>, today: TaskDate) {
        let past = days.filter { $0 <= today }
        total = past.count
        unit = goal.unit
        var row = 0
        var met = 0
        var finished = 0
        for period in goal.periods(of: past, through: today) {
            if period.isMet {
                row += 1
            } else if period.end >= today || period.isFirst {
                continue
            } else {
                row = 0
            }
            guard period.end < today else { continue }
            finished += 1
            if period.isMet { met += 1 }
        }
        inARow = row
        self.met = met
        self.finished = finished
    }
}

/// A week or a month of a goal counted in them, one box of the overview.
public struct HabitOverviewPeriod: Sendable, Hashable {
    public enum Mark: Sendable, Hashable {
        case met
        /// Done at least once, not as often as the goal asks.
        case partlyMet
        case notMet
        /// Before the period of the first recorded day, where counting starts: never looks missed.
        case beforeStart
    }

    public let start: TaskDate
    public let end: TaskDate
    /// Recorded days of the period up to today.
    public let done: Int
    public let mark: Mark
    /// The period of today.
    public let isRunning: Bool

    /// The last 52 weeks or the last 24 months, the oldest first; empty for a goal of days.
    public static func last(goal: HabitGoal, days: Set<TaskDate>, today: TaskDate) -> [HabitOverviewPeriod] {
        let count: Int
        switch goal {
        case .perWeek: count = 52
        case .perMonth: count = 24
        case .daily, .weekdays, .unreadable: return []
        }
        let past = days.filter { $0 <= today }
        let first = past.min()
        var result: [HabitOverviewPeriod] = []
        var day: TaskDate? = today
        while result.count < count, let current = day, let period = goal.period(containing: current) {
            let done = past.count { $0 >= period.start && $0 <= period.end }
            let isRunning = result.isEmpty
            let started = first.map { $0 <= period.end } ?? false
            let mark: Mark =
                if done >= period.target {
                    .met
                } else if done > 0 {
                    .partlyMet
                } else if started || isRunning {
                    .notMet
                } else {
                    .beforeStart
                }
            result.append(
                HabitOverviewPeriod(
                    start: period.start, end: period.end, done: done, mark: mark, isRunning: isRunning))
            day = period.start.adding(days: -1)
        }
        return result.reversed()
    }
}

/// A day of the overview of the last weeks.
public struct HabitOverviewDay: Sendable, Hashable {
    public enum Mark: Sendable, Hashable {
        case done
        /// An empty day of a finished period that was missed.
        case missed
        case empty
        case future
    }

    public let date: TaskDate
    public let mark: Mark

    /// Whole weeks from Monday, the oldest first; the last one holds `today`.
    public static func weeks(
        _ count: Int = 12, goal: HabitGoal, days: Set<TaskDate>, today: TaskDate
    ) -> [[HabitOverviewDay]] {
        let monday = today.monday
        guard count > 0, let start = monday.adding(days: -7 * (count - 1)), let end = monday.adding(days: 6)
        else { return [] }
        let all = self.days(from: start, through: end, goal: goal, days: days, today: today)
        return stride(from: 0, to: all.count, by: 7).map { Array(all[$0..<min($0 + 7, all.count)]) }
    }

    /// Every day from `start` to `end`, each with its mark.
    public static func days(
        from start: TaskDate, through end: TaskDate, goal: HabitGoal, days: Set<TaskDate>, today: TaskDate
    ) -> [HabitOverviewDay] {
        let past = days.filter { $0 <= today }
        // Only the periods that reach into the range: a long history is not searched for every day.
        let missed = goal.periods(of: past, through: today)
            .filter { !$0.isMet && !$0.isFirst && $0.end < today && $0.end >= start && $0.start <= end }
        var result: [HabitOverviewDay] = []
        var next: TaskDate? = start
        while let date = next, date <= end {
            let mark: Mark =
                if date > today {
                    .future
                } else if days.contains(date) {
                    .done
                } else if missed.contains(where: { $0.start <= date && date <= $0.end }) {
                    .missed
                } else {
                    .empty
                }
            result.append(HabitOverviewDay(date: date, mark: mark))
            next = date.adding(days: 1)
        }
        return result
    }
}

/// The days a goal is counted over.
private struct HabitPeriod {
    let start: TaskDate
    let end: TaskDate
    let target: Int
    var isMet = false
    var isFirst = false
}

extension TaskDate {
    fileprivate var monday: TaskDate {
        adding(days: -(TaskWeekday.allCases.firstIndex(of: weekday) ?? 0)) ?? .earliest
    }
}

extension HabitGoal {
    fileprivate var isReadable: Bool {
        if case .unreadable = self { false } else { true }
    }

    fileprivate var unit: HabitUnit {
        switch self {
        case .daily, .weekdays, .unreadable: .days
        case .perWeek: .weeks
        case .perMonth: .months
        }
    }

    /// Nil for an unreadable goal and for a day that is not one of the chosen days.
    fileprivate func period(containing day: TaskDate) -> HabitPeriod? {
        switch self {
        case .daily:
            return HabitPeriod(start: day, end: day, target: 1)
        case .weekdays(let chosen):
            return chosen.contains(day.weekday) ? HabitPeriod(start: day, end: day, target: 1) : nil
        case .perWeek(let target):
            let monday = day.monday
            return HabitPeriod(start: monday, end: monday.adding(days: 6) ?? .latest, target: target)
        case .perMonth(let target):
            let length = TaskDate.daysInMonth(year: day.year, month: day.month)
            guard let start = TaskDate(year: day.year, month: day.month, day: 1),
                let end = TaskDate(year: day.year, month: day.month, day: length)
            else { return nil }
            return HabitPeriod(start: start, end: end, target: target)
        case .unreadable:
            return nil
        }
    }

    /// The periods from the one of the first recorded day to the one of `today`, the oldest first.
    fileprivate func periods(of days: Set<TaskDate>, through today: TaskDate) -> [HabitPeriod] {
        guard isReadable, let first = days.min() else { return [] }
        var result: [HabitPeriod] = []
        var day: TaskDate? = first
        let sorted = days.sorted()
        var index = 0
        while let current = day, current <= today {
            guard var period = period(containing: current) else {
                day = current.adding(days: 1)
                continue
            }
            while index < sorted.count, sorted[index] < period.start { index += 1 }
            var count = 0
            while index < sorted.count, sorted[index] <= period.end {
                count += 1
                index += 1
            }
            period.isMet = count >= period.target
            period.isFirst = period.start <= first && first <= period.end
            result.append(period)
            day = period.end.adding(days: 1)
        }
        return result
    }
}
