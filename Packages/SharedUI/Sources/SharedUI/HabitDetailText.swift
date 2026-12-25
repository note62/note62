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
        var parts: [String] = []
        if let goal = goal(habit.goal, locale: locale) {
            // A day has nothing to count.
            switch habit.goal {
            case .perWeek, .perMonth:
                if let progress = habit.status.progress {
                    parts.append(goal + ", " + String(localized: "now \(progress.done) of \(progress.target)") + ".")
                } else {
                    parts.append(goal + ".")
                }
            default: parts.append(goal + ".")
            }
        } else if case .unreadable(let written) = habit.goal, !written.isEmpty {
            parts.append("“\(written)”.")
        }
        parts.append(state(habit.status))
        return parts.joined(separator: " ")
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
            Figure(value: String(localized: "\(met) of \(finished)"), label: metLabel),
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

    private static func date(_ day: TaskDate, _ style: Date.FormatStyle, locale: Locale) -> String {
        CalendarMonths.text(day, style, in: CalendarMonths.monday, locale: locale)
    }
}

extension String {
    /// Czech writes the names of months in lower case, which does not start a caption.
    fileprivate func capitalizedFirst(_ locale: Locale) -> String {
        prefix(1).uppercased(with: locale) + dropFirst()
    }
}
