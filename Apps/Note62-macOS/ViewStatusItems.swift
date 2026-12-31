import SharedUI
import SwiftUI
import TasksKit

/// The summary of the board or calendar of tasks that is open, in the status bar (docs/09): the numbers of the tasks
/// of the lanes, or of the month, and what narrows the view. "Overdue" and "without a date" are buttons that open the
/// view of tasks that lists them. Nothing for a table and until the index is ready.
struct ViewStatusItems: View {
    let session: VaultSession
    let summary: ViewSummary
    let fit: StatusBarFit

    var body: some View {
        switch summary {
        case .board(let board): boardItems(board)
        case .calendar(let calendar): calendarItems(calendar)
        }
    }

    @ViewBuilder private func boardItems(_ board: BoardSummary) -> some View {
        if board.isTasks {
            if fit.shows(.openTasks) { Text("\(board.open) open") }
            if fit.shows(.notableTasks) { Text("\(board.inProgress) in progress") }
            if fit.shows(.doneTasks) { Text("\(board.done) done") }
        } else if fit.shows(.openTasks) {
            Text("\(board.cards) cards")
        }
        filter(board.filter)
    }

    @ViewBuilder private func calendarItems(_ calendar: CalendarSummary) -> some View {
        if fit.shows(.openTasks) {
            Text(
                verbatim: String(
                    localized: "calendar.monthTotals", defaultValue: "\(Self.monthName(calendar.month)):"))
            Text("\(calendar.tasks) tasks")
        }
        if calendar.overdue > 0 {
            StatusItemButton(
                help: "Show the overdue tasks", action: { session.showTaskView(.overdue) },
                label: { OverdueBadge { Text("\(calendar.overdue) overdue") } })
        }
        if calendar.undated > 0, fit.shows(.undatedTasks) {
            StatusItemButton(
                help: "Show the tasks without a due date", action: { session.showTaskView(.noDate) },
                label: { Text("\(calendar.undated) without a date") })
        }
        if calendar.hiddenFinished > 0, fit.shows(.doneTasks) {
            Text("Done hidden (\(calendar.hiddenFinished))")
        }
        filter(calendar.filter)
    }

    @ViewBuilder private func filter(_ text: String?) -> some View {
        if let text, fit.shows(.filter) { Text("Filter: \(text)") }
    }

    /// The name of the month alone, in the nominative ("prosinec" becomes "Prosinec").
    static func monthName(_ month: TaskDate) -> String {
        ViewText.date(month, style: .dateTime.month(.wide)).localizedCapitalized
    }
}
