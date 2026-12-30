import Foundation
import IndexKit
import TasksKit
import VaultKit

/// The result of a view: the data model its UI draws.
public enum ViewResult: Sendable, Hashable {
    case table(TableResult)
    case kanban(KanbanBoard)
    case calendar(CalendarModel)
}

/// Evaluates view definitions over the index (docs/18). Values are read from the index, not from the files; what
/// the index does not have (a note changed a moment ago) is as stale as the index is.
public struct ViewEngine: Sendable {
    let index: VaultIndex
    public let context: ViewContext

    public init(index: VaultIndex, context: ViewContext) {
        self.index = index
        self.context = context
    }

    /// Evaluates a definition. `calendarRange` is the days a calendar shows (the month of today by default); it
    /// is not used by the other types.
    public func evaluate(_ definition: ViewDefinition, calendarRange: CalendarRange? = nil) async throws -> ViewResult {
        let loader = ViewDataLoader(index: index)
        switch definition.layout {
        case .table:
            let notes = try await loader.notes(
                in: definition.source, needs: ViewNeeds(fields: definition.referencedFields))
            return .table(definition.evaluateTable(notes, context: context))
        case .kanban(let layout):
            if layout.items == .notes {
                let notes = try await loader.notes(
                    in: definition.source, needs: ViewNeeds(fields: definition.referencedFields))
                return .kanban(definition.evaluateKanban(notes: notes, context: context))
            }
            let records = try await taskRecords(definition.source, loader)
            return .kanban(definition.evaluateKanban(tasks: records, context: context))
        case .calendar(let layout):
            let records = try await taskRecords(definition.source, loader)
            let isTemplate = index.templatesLeftOutFilter(folder: layout.dailyFolder)
            let all = try await index.notes(inFolder: layout.dailyFolder).filter { !isTemplate($0.path) }
            return .calendar(
                definition.evaluateCalendar(
                    tasks: records, range: calendarRange ?? monthOfToday,
                    dailyNotes: CalendarModel.dailyNotes(in: all, folder: nil), context: context))
        }
    }

    private func taskRecords(_ source: ViewSource, _ loader: ViewDataLoader) async throws -> [TaskRecord] {
        let notes = try await loader.notes(in: source, needs: [])
        let titles = Dictionary(notes.map { ($0.id, $0.title) }, uniquingKeysWith: { first, _ in first })
        // A board or calendar of tasks is an overview: it leaves out what every overview does (docs/07).
        let shown = try await index.overviewNoteIDs(folder: source.folder)
        return try await loader.tasks(of: notes.map(\.id).filter(shown.contains)).map {
            TaskRecord(task: $0, noteTitle: titles[$0.noteID] ?? "")
        }
    }

    /// From the first to the last day of the month of today.
    private var monthOfToday: ClosedRange<TaskDate> {
        let today = context.today
        let first = TaskDate(year: today.year, month: today.month, day: 1) ?? today
        let last = first.adding(months: 1).flatMap { $0.adding(days: -1) } ?? today
        return first...last
    }
}
