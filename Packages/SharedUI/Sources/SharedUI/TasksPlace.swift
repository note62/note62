import IconKit
import SwiftUI
import TasksKit
import ViewsKit

// The list of the views of tasks (docs/07, "Pohledy"): one order, names, icons and numbers for the panel of the Mac,
// the iPhone and the iPad, and what the place Tasks of the iPhone and the iPad shows over that list.

extension TaskViewKind {
    /// The views of the list, in its order.
    public static let listed: [TaskViewKind] = [
        .today, .byArea, .byPriority, .overdue, .inProgress, .upcoming, .noDate, .postponed, .done,
    ]
}

extension NewViewKind {
    /// The board and the calendar of tasks, which stand under the heading Task Views before the saved views.
    public static let listedTaskViews: [NewViewKind] = [.taskBoard, .calendar]
}

extension TaskViewCounts {
    /// The number beside a view of the list; a view by tag is not in it.
    public func count(of kind: TaskViewKind) -> Int? {
        switch kind {
        case .today: today
        case .byArea: byArea
        case .byPriority: byPriority
        case .overdue: overdue
        case .inProgress: inProgress
        case .upcoming: upcoming
        case .noDate: noDate
        case .postponed: postponed
        case .done: done
        case .tag: nil
        }
    }
}

extension TaskViewTitle {
    /// The name of the board and of the calendar in the list, which is shorter than the one of a tab.
    public static func string(_ kind: NewViewKind) -> String {
        kind == .taskBoard ? String(localized: "Kanban") : ViewTypeName.name(of: kind)
    }

    public static func symbol(_ kind: NewViewKind) -> AppIcon {
        switch kind {
        case .table: .table
        case .noteBoard, .taskBoard: .kanban
        case .calendar: .calendar
        }
    }

    /// The icon of a saved view.
    public static func symbol(_ item: SavedViewItem) -> AppIcon {
        switch item.layout {
        case .table?: .table
        case .kanban?: .kanban
        case .calendar?: .calendar
        case nil: .views
        }
    }
}

/// The number at the end of a row of a list. Folders and notes leave out a zero, the views of tasks show it.
public enum RowCount {
    public static func shown(_ count: Int?, showsZero: Bool) -> Int? {
        guard let count, count > 0 || showsZero else { return nil }
        return count
    }
}

/// What lies over the list of the views of tasks.
public enum TasksRoute: Hashable, Sendable {
    case view(TaskViewKind)
    /// The board or the calendar of tasks.
    case fixed(NewViewKind)
    /// A saved view over tasks, by its name.
    case saved(String)
    /// The detail of the habit of a note.
    case habit(String)
    /// The note of a task, of a card or of a habit.
    case note
}

/// What the place Tasks of the iPhone and the iPad shows: Today at first and on every new day, otherwise what was
/// opened last.
public struct TasksPlace: Equatable, Sendable {
    /// What lies over the list, the list itself when it is empty.
    public var path: [TasksRoute] = [.view(.today)] {
        didSet { if let first = path.first, first != .note { marked = first } }
    }
    /// The row of the list that was opened last.
    public private(set) var marked = TasksRoute.view(.today)
    private var day: TaskDate?

    public init() {}

    public var showsToday: Bool { path.first == .view(.today) }

    public mutating func showToday() { path = [.view(.today)] }

    public mutating func showList() { path = [] }

    /// On a new day Tasks show Today. An open note stays, with Today under it.
    public mutating func follow(_ today: TaskDate?) {
        guard let today, today != day else { return }
        let isNewDay = day != nil
        day = today
        guard isNewDay else { return }
        path = path.last == .note ? [.view(.today), .note] : [.view(.today)]
    }
}
