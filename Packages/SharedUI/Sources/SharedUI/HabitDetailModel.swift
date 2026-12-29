import EditorKit
import Foundation
import Observation
import TasksKit

/// What the detail of a habit (#1052) is computed from.
struct HabitDetailRequest: Hashable, Sendable {
    let goal: HabitGoal
    let days: Set<TaskDate>
    let today: TaskDate
    /// The first day of the shown month.
    let month: TaskDate
}

/// The numbers of the detail of a habit. All of them come from `TasksKit`.
struct HabitDetailFigures: Equatable, Sendable {
    let request: HabitDetailRequest
    let statistics: HabitStatistics
    /// The overview of the last weeks, the oldest first.
    let weeks: [[HabitOverviewDay]]
    /// The boxes of a goal counted in weeks or months; empty for a goal of days.
    let periods: [HabitOverviewPeriod]
    /// The weeks of the shown month from Monday; nil is a day of a neighbouring month.
    let month: [[HabitOverviewDay?]]

    init(_ request: HabitDetailRequest) {
        self.request = request
        let (goal, days, today) = (request.goal, request.days, request.today)
        statistics = HabitStatistics(goal: goal, days: days, today: today)
        weeks = HabitOverviewDay.weeks(goal: goal, days: days, today: today)
        periods = HabitOverviewPeriod.last(goal: goal, days: days, today: today)
        let grid = MonthGrid.weeks(of: request.month, firstWeekday: 2).filter { $0.contains(where: \.inMonth) }
        let inMonth = grid.joined().filter(\.inMonth).map(\.date)
        let marked =
            inMonth.first.flatMap { first in
                inMonth.last.map {
                    HabitOverviewDay.days(from: first, through: $0, goal: goal, days: days, today: today)
                }
            } ?? []
        let byDate = Dictionary(marked.map { ($0.date, $0) }, uniquingKeysWith: { first, _ in first })
        month = grid.map { week in week.map { $0.inMonth ? byDate[$0.date] : nil } }
    }
}

/// The detail of one habit: which month it shows, its numbers and the check of a day.
@MainActor
@Observable
final class HabitDetailModel {
    let session: VaultSession
    let path: String
    /// Nil is the month of today, which it keeps following over midnight.
    private var chosenMonth: TaskDate?
    private(set) var figures: HabitDetailFigures?
    /// The question before a day is removed.
    var removal: HabitRemoval?

    init(session: VaultSession, path: String) {
        self.session = session
        self.path = path
    }

    /// Nil when the note is no habit any more: moved, deleted, locked or without its key.
    var habit: Habit? { session.habits.first { $0.path == path } }

    var today: TaskDate? {
        // Read so that midnight and a changed clock are noticed.
        _ = session.dayRevision
        return session.habitToday
    }

    /// The first day of the shown month.
    var month: TaskDate? { chosenMonth ?? today.map(Self.monthStart) }

    var canShowNextMonth: Bool { chosenMonth != nil }

    func showMonth(offset: Int) {
        guard let month, let today,
            let shown = CalendarMonths.month(month, offset: offset, in: CalendarMonths.monday)
        else { return }
        chosenMonth = shown < Self.monthStart(today) ? shown : nil
    }

    var request: HabitDetailRequest? {
        guard let habit, let today, let month else { return nil }
        return HabitDetailRequest(goal: habit.goal, days: habit.days, today: today, month: month)
    }

    /// Computes the numbers of the present request, off the main thread: a record may hold thousands of days.
    func refresh() async {
        guard let request, figures?.request != request else { return }
        let computed = await OffMain.job { HabitDetailFigures(request) }.value
        // A newer request has its own refresh.
        if computed.request == self.request { figures = computed }
    }

    /// Adds the day to the record or asks to remove it; a day to come is left alone.
    func toggle(_ day: TaskDate) {
        guard let habit, let today, day <= today else { return }
        removal = session.toggleHabit(atPath: path, checked: !habit.days.contains(day), on: day)
    }

    /// Why the last check was not written.
    var failureMessage: String? { session.habitFailure.map(Self.message) }

    static func message(_ failure: TaskEditFailure) -> String {
        switch failure {
        // The message of a refused task speaks of dates in its text.
        case .refused: String(localized: "The day could not be saved.")
        default: TaskEditFailureText.message(failure)
        }
    }

    private static func monthStart(_ day: TaskDate) -> TaskDate {
        CalendarMonths.start(of: day, in: CalendarMonths.monday)
    }
}
