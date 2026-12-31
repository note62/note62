import Foundation
import TasksKit
import ViewsKit

/// The words of the detail of a habit (#1052).
enum HabitDetailText {
    struct Figure: Equatable {
        let value: String
        let label: String
    }

    static func goal(_ goal: HabitGoal, locale: Locale) -> String? {
        switch goal {
        case .daily: return String(localized: "Every day")
        case .weekdays(let days):
            let names = TaskWeekday.allCases.enumerated().filter { days.contains($0.element) }
                .map { weekdays(locale: locale)[$0.offset] }
            return names.joined(separator: ", ")
        case .perWeek(let count): return String(localized: "\(count)× a week")
        case .perMonth(let count): return String(localized: "\(count)× a month")
        case .unreadable: return nil
        }
    }

    static func state(_ status: HabitStatus) -> String {
        switch status.state {
        case .done: String(localized: "Done.")
        case .doneToday: String(localized: "Done for today.")
        case .open:
            if status.isPlannedToday {
                String(localized: "There is still time.")
            } else {
                String(localized: "Not planned for today.")
            }
        case .urgent: String(localized: "Today can no longer be skipped.")
        case .missed: String(localized: "It will not work out this time.")
        case .unreadableGoal: String(localized: "The goal cannot be read.")
        }
    }

    /// The line under the name: the goal, how far the period is and the state.
    static func summary(_ habit: Habit, locale: Locale) -> String {
        if let met = metPeriod(habit), let goal = goal(habit.goal, locale: locale) {
            return sentences(goal, met)
        }
        let state = state(habit.status)
        guard let goal = goalWords(habit, locale: locale) else { return state }
        guard let progress = progress(habit) else { return sentences(goal, state) }
        return String(localized: "habit.goalProgressAndState", defaultValue: "\(goal), \(progress). \(state)")
    }

    /// The goal as words; an unreadable one as it was written, nil when nothing was.
    static func goalWords(_ habit: Habit, locale: Locale) -> String? {
        if case .unreadable(let written) = habit.goal {
            return written.isEmpty ? nil : String(localized: "habit.writtenGoal", defaultValue: "“\(written)”")
        }
        return goal(habit.goal, locale: locale)
    }

    /// What the strip of a habit note says below its goal, in the words of the detail.
    static func stateWords(_ habit: Habit) -> String {
        if case .unreadable = habit.goal { return unreadableHint }
        if let met = metPeriod(habit) { return met }
        guard let progress = progress(habit) else { return state(habit.status) }
        return sentences(progress, state(habit.status))
    }

    /// Words and the sentence behind them: "Every day. Done for today."
    private static func sentences(_ words: String, _ sentence: String) -> String {
        String(localized: "habit.wordsAndSentence", defaultValue: "\(words). \(sentence)")
    }

    static var unreadableHint: String {
        String(
            localized:
                "The goal cannot be read, so there are no statistics. Write for example “every day”, “3x week” or “10x month”."
        )
    }

    /// "now 1 of 3" of a week or a month; a day has nothing to count.
    private static func progress(_ habit: Habit) -> String? {
        switch habit.goal {
        case .perWeek, .perMonth:
            habit.status.progress.map { String(localized: "now \($0.done) of \($0.target)") }
        case .daily, .weekdays, .unreadable: nil
        }
    }

    /// A met week or month says how often it was done: "2 of 1" reads as a mistake.
    private static func metPeriod(_ habit: Habit) -> String? {
        guard habit.status.state == .done, let done = habit.status.progress?.done else { return nil }
        switch habit.goal {
        case .perWeek: return String(localized: "Done, \(done)× this week.")
        case .perMonth: return String(localized: "Done, \(done)× this month.")
        case .daily, .weekdays, .unreadable: return nil
        }
    }

    /// What a box of a week or a month shows on hover or a tap: its range and how often it was done.
    static func period(_ period: HabitOverviewPeriod, unit: HabitUnit, locale: Locale) -> String {
        let range = range(period, unit: unit, locale: locale)
        if period.mark == .beforeStart { return String(localized: "\(range): before the start") }
        return String(localized: "\(range): done \(period.done)×")
    }

    /// What VoiceOver says of a box of a week or a month.
    static func spokenPeriod(_ period: HabitOverviewPeriod, unit: HabitUnit, locale: Locale) -> String {
        var parts = [range(period, unit: unit, locale: locale)]
        if period.isRunning {
            parts.append(unit == .months ? String(localized: "this month") : String(localized: "this week"))
        }
        switch period.mark {
        case .met: parts.append(String(localized: "met"))
        case .partlyMet: parts.append(String(localized: "partly met"))
        case .notMet: parts.append(String(localized: "not met"))
        case .beforeStart: parts.append(String(localized: "before the start"))
        }
        if period.mark != .beforeStart { parts.append(String(localized: "done \(period.done)×")) }
        return parts.joined(separator: ", ")
    }

    private static func range(_ period: HabitOverviewPeriod, unit: HabitUnit, locale: Locale) -> String {
        if unit == .months { return month(period.start, locale: locale) }
        let start = date(period.start, .dateTime.day().month(.abbreviated), locale: locale)
        let end = date(period.end, .dateTime.day().month(.abbreviated).year(), locale: locale)
        return start + " – " + end
    }

    static func statistics(_ statistics: HabitStatistics) -> [Figure] {
        let (row, met, finished) = (statistics.inARow, statistics.met, statistics.finished)
        let inARow: String
        let metLabel: String
        switch statistics.unit {
        case .days:
            inARow = String(localized: "\(row) days")
            metLabel = String(localized: "days met")
        case .weeks:
            inARow = String(localized: "\(row) weeks")
            metLabel = String(localized: "weeks met")
        case .months:
            inARow = String(localized: "\(row) months")
            metLabel = String(localized: "months met")
        }
        return [
            Figure(value: inARow, label: String(localized: "in a row")),
            Figure(value: finished == 0 ? "–" : String(localized: "\(met) of \(finished)"), label: metLabel),
            Figure(value: "\(statistics.total)×", label: String(localized: "in total")),
        ]
    }

    /// Monday first.
    static func weekdays(locale: Locale) -> [String] {
        var calendar = CalendarMonths.monday
        calendar.locale = locale
        let symbols = calendar.shortStandaloneWeekdaySymbols
        return Array(symbols[1...]) + [symbols[0]]
    }

    static func month(_ month: TaskDate, locale: Locale) -> String {
        date(month, .dateTime.month(.wide).year(), locale: locale).capitalizedFirst(locale)
    }

    /// What VoiceOver says of a day of the calendar.
    static func day(_ day: HabitOverviewDay, today: TaskDate, locale: Locale) -> String {
        var parts = [date(day.date, .dateTime.weekday(.wide).day().month(.wide).year(), locale: locale)]
        if day.date == today { parts.append(String(localized: "today")) }
        switch day.mark {
        case .done: parts.append(String(localized: "done"))
        case .missed: parts.append(String(localized: "missed"))
        case .empty: parts.append(String(localized: "not done"))
        case .future: parts.append(String(localized: "still to come"))
        }
        return parts.joined(separator: ", ")
    }

    /// What VoiceOver says of a week of the overview.
    static func week(_ week: [HabitOverviewDay], locale: Locale) -> String {
        guard let first = week.first?.date else { return "" }
        let start = date(first, .dateTime.day().month(.wide), locale: locale)
        let done = week.count { $0.mark == .done }
        let missed = week.count { $0.mark == .missed }
        var parts = [String(localized: "Week from \(start)"), String(localized: "days done: \(done)")]
        if missed > 0 { parts.append(String(localized: "days missed: \(missed)")) }
        return parts.joined(separator: ", ")
    }

    static func date(_ day: TaskDate, _ style: Date.FormatStyle, locale: Locale) -> String {
        CalendarMonths.text(day, style, in: CalendarMonths.monday, locale: locale)
    }
}

extension String {
    /// Czech writes the names of months in lower case, which does not start a caption.
    fileprivate func capitalizedFirst(_ locale: Locale) -> String {
        prefix(1).uppercased(with: locale) + dropFirst()
    }
}
