import Foundation

extension ViewLayout {
    /// Whether the cards or rows of a view of this layout are tasks: a board of tasks and the calendar (it shows
    /// tasks by their due dates, docs/18). A table and a board of notes show notes.
    public var showsTasks: Bool {
        switch self {
        case .table: false
        case .kanban(let board): board.items == .tasks
        case .calendar: true
        }
    }
}

extension ViewDefinition {
    /// Whether the view is "over tasks": it is listed in the Tasks section of the sidebar as well as in Views.
    public var isTaskView: Bool { layout.showsTasks }
}
