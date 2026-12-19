import Foundation
import TasksKit
import ViewsKit

/// The numbers the status bar shows while a board or the calendar of tasks is open (docs/09). They are counted from
/// the same data the view draws (the cards of the lanes, the entries of the days), so the bar and the view never
/// disagree.
public enum ViewSummary: Equatable, Sendable {
    case board(BoardSummary)
    case calendar(CalendarSummary)

    /// The summary of the view as the person sees it; `nil` for a table and while nothing is loaded.
    @MainActor public static func make(for model: ViewPanelModel) -> ViewSummary? {
        let filter = ViewFilterText.describe(model.definition)
        switch model.result {
        case .kanban(let board)?:
            return .board(BoardSummary.make(board: board, filter: filter))
        case .calendar(let calendar)?:
            return .calendar(
                CalendarSummary.make(
                    calendar: calendar, month: model.month, today: model.today,
                    showsFinished: model.showsFinishedTasks, filter: filter))
        case .table?, nil:
            return nil
        }
    }
}

/// A board: the cards of the lanes by the state of their task.
public struct BoardSummary: Equatable, Sendable {
    /// The cards are tasks (otherwise notes, which have no state).
    public var isTasks: Bool
    public var cards: Int
    public var open: Int
    public var inProgress: Int
    public var done: Int
    /// The settings that narrow the view ("#work, priority = high"), `nil` when nothing does.
    public var filter: String?

    public static func make(board: KanbanBoard, filter: String?) -> BoardSummary {
        var seen = Set<String>()
        var summary = BoardSummary(
            isTasks: board.layout.items == .tasks, cards: 0, open: 0, inProgress: 0, done: 0, filter: filter)
        for card in board.lanes.lazy.flatMap(\.cards) where seen.insert(card.id).inserted {
            summary.cards += 1
            switch card.taskState {
            case .open?: summary.open += 1
            case .inProgress?: summary.inProgress += 1
            case .done?: summary.done += 1
            case .cancelled?, .postponed?, nil: break
            }
        }
        return summary
    }
}

/// The month the calendar shows.
public struct CalendarSummary: Equatable, Sendable {
    /// The first day of the month.
    public var month: TaskDate
    /// The tasks shown on the days of the month (a preview of a repeated task is not a task).
    public var tasks: Int
    /// Open and in-progress tasks of the month that are due before today.
    public var overdue: Int
    /// The tasks without a date, which the calendar lists beside the grid.
    public var undated: Int
    /// The done and cancelled tasks of the month that the calendar hides; 0 when it shows them.
    public var hiddenFinished: Int
    public var filter: String?

    /// - Parameters:
    ///   - calendar: the calendar as the engine returned it, with the finished tasks.
    ///   - showsFinished: whether the person sees the finished tasks; if not, they are counted as hidden.
    public static func make(
        calendar: CalendarModel, month: TaskDate, today: TaskDate, showsFinished: Bool, filter: String?
    ) -> CalendarSummary {
        let entries = calendar.days
            .filter { $0.date.year == month.year && $0.date.month == month.month }
            .flatMap(\.entries)
            .filter { !$0.isPreview }
        func finished(_ entry: CalendarEntry) -> Bool { entry.state == .done || entry.state == .cancelled }
        let shown = showsFinished ? entries : entries.filter { !finished($0) }
        let undated = calendar.undated.filter { showsFinished || !finished($0) }
        return CalendarSummary(
            month: month, tasks: shown.count,
            overdue: shown.filter { ($0.state == .open || $0.state == .inProgress) && ($0.due?.date ?? today) < today }
                .count,
            undated: undated.count,
            hiddenFinished: showsFinished ? 0 : entries.count - shown.count, filter: filter)
    }
}

/// The text of what narrows a view: the folder, the tags and the filters of its definition.
enum ViewFilterText {
    static func describe(_ definition: ViewDefinition) -> String? {
        var parts: [String] = []
        if let folder = definition.source.folder, !folder.isEmpty { parts.append(folder) }
        parts += definition.source.tags.map { "#\($0)" }
        parts += definition.filters.map(text(of:))
        return parts.isEmpty ? nil : parts.joined(separator: ", ")
    }

    private static func text(of filter: ViewFilter) -> String {
        let field = filter.field
        return switch filter.condition {
        case .equals(let value): "\(field) = \(value)"
        case .notEquals(let value): "\(field) ≠ \(value)"
        case .less(let value): "\(field) < \(value)"
        case .lessOrEqual(let value): "\(field) ≤ \(value)"
        case .greater(let value): "\(field) > \(value)"
        case .greaterOrEqual(let value): "\(field) ≥ \(value)"
        case .contains(let value): "\(field) ~ \(value)"
        case .isEmpty: "\(field) = ∅"
        case .isNotEmpty: "\(field) ≠ ∅"
        case .withinLastDays(let days): "\(field) ≤ \(days) d"
        }
    }
}
