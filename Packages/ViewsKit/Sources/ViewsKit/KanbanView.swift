import Foundation
import IndexKit
import TasksKit

/// A card of a board: a note, or a task of a note.
public struct KanbanCard: Sendable, Hashable {
    /// The path of the note for a note card, the identity of the task (docs/07) for a task card.
    public var id: String
    public var noteID: UUID
    public var notePath: String
    /// The title of the note, or the text of the task.
    public var title: String
    public var due: ViewDate?
    public var priority: TaskPriority?
    public var tags: [String]
    /// 0-based line of the task in its note, nil for a note card.
    public var line: Int?
    public var taskState: TaskState?
    /// The line of the task as the index has it, so a move can tell the task has changed meanwhile.
    var taskSource: String?
    /// The value of the property the lanes are made by (note cards).
    var laneValue: ViewValue
}

public struct KanbanLane: Sendable, Hashable {
    /// The value or state of the lane; nil for the lane of cards without a value.
    public var id: String?
    public var cards: [KanbanCard]
    public var limit: Int?

    /// More cards than the limit (WIP) allows.
    public var isOverLimit: Bool { limit.map { cards.count > $0 } ?? false }
}

/// A board (docs/18): the lanes with their cards, and what moving a card means.
public struct KanbanBoard: Sendable, Hashable {
    public var layout: KanbanLayout
    public var lanes: [KanbanLane]
    let context: ViewContext

    public var cardCount: Int { lanes.reduce(0) { $0 + $1.cards.count } }

    /// The edit that moves a card to a lane (`nil`: the lane without a value). Nothing is written: pass it to a
    /// ``ViewEditor``. A note card gets the value of the lane in the property; a task card gets the state (`done`
    /// adds `done:` with today's date, a recurring task is completed as in docs/07) or the tag of the lane
    /// instead of the other lane tags.
    ///
    /// - Parameter destinationLaneIDs: the lanes of the board the card is dropped on, when that is another board of
    ///   the same grouping (it can show other lanes than this one); the lane is validated against them instead of
    ///   the lanes of this board.
    public func edit(
        movingCard cardID: String, toLane laneID: String?, destinationLaneIDs: [String?]? = nil
    ) throws -> ViewEdit {
        guard let card = lanes.lazy.flatMap(\.cards).first(where: { $0.id == cardID }) else {
            throw ViewEditError.unknownCard(cardID)
        }
        let validLanes = destinationLaneIDs ?? lanes.map(\.id)
        guard validLanes.contains(where: { $0 == laneID }) || laneID == nil else {
            throw ViewEditError.unknownLane(laneID ?? "")
        }
        switch layout.by {
        case .property(let key):
            let value = laneID.map { laneValue(of: $0) }
            return .setProperty(notePath: card.notePath, key: key, value: value, expected: .value(card.laneValue))
        case .state:
            guard let id = laneID, let state = TaskStateName(rawValue: id)?.taskState else {
                throw ViewEditError.unknownLane(laneID ?? "")
            }
            return try taskEdit(card, .setState(state, today: context.today))
        case .tag:
            return try taskEdit(card, .setLaneTag(lanes: layout.lanes, tag: laneID))
        }
    }

    /// The value a lane stands for, of the type the property has: that of a card already in the lane, else the
    /// type of the other cards (a bool, a number, a link), else a whole number when it is written as one.
    private func laneValue(of id: String) -> ViewValue {
        let values = lanes.flatMap(\.cards).map(\.laneValue).filter { !$0.isEmpty }
        if let same = values.first(where: { $0.displayText == id }) { return same }
        if let type = values.first?.type, type != .list, let parsed = ViewValue.parse(id, as: type) {
            let readsBack = parsed.displayText == id || type == .text || type == .link
            if readsBack { return parsed }
        }
        if let number = Int(id), String(number) == id, number.magnitude < 1_000_000_000_000_000 {
            return .number(Double(number))
        }
        return .text(id)
    }

    private func taskEdit(_ card: KanbanCard, _ change: TaskChange) throws -> ViewEdit {
        guard let line = card.line, let source = card.taskSource else { throw ViewEditError.unknownCard(card.id) }
        return .updateTask(notePath: card.notePath, line: line, expectedSource: source, change: change)
    }
}

extension TaskStateName {
    var taskState: TaskState {
        switch self {
        case .open: .open
        case .inProgress: .inProgress
        case .done: .done
        case .cancelled: .cancelled
        case .postponed: .postponed
        }
    }

    init(_ state: TaskState) {
        switch state {
        case .open: self = .open
        case .inProgress: self = .inProgress
        case .done: self = .done
        case .cancelled: self = .cancelled
        case .postponed: self = .postponed
        }
    }
}

/// A task with the title of its note, for the filters and the order of a view of tasks.
struct TaskRecord: Sendable, Hashable {
    var task: IndexedTask
    var noteTitle: String

    /// The values filters and sorting can use for a task: `state`, `text`, `due`, `priority` (1...3), `tags`,
    /// `done`, `path`, `note` (the title of the note) and `line`.
    func value(of field: String) -> ViewValue {
        let item = task.task
        switch field {
        case "state": return .text(TaskStateName(item.state).rawValue)
        case "text": return .text(item.text)
        case "due":
            guard let due = item.due else { return .empty }
            return .date(ViewDate(day: due.date, secondOfDay: due.time.map { $0.hour * 3600 + $0.minute * 60 }))
        case "priority": return item.priority.map { .number(Double($0.rawValue)) } ?? .empty
        case "tags": return .list(item.tags.map { .text($0) })
        case "done": return item.completedOn.map { .date(ViewDate(day: $0)) } ?? .empty
        case "path": return .text(task.notePath)
        case "note": return .text(noteTitle)
        case "line": return .number(Double(task.line))
        default: return .empty
        }
    }

    /// Due date (none last, a date without a time first), priority (`!!!` first), then note path and line.
    static func defaultOrder(_ lhs: TaskRecord, _ rhs: TaskRecord) -> Bool {
        switch (lhs.task.task.due, rhs.task.task.due) {
        case (let a?, let b?) where a != b: return a < b
        case (nil, _?): return false
        case (_?, nil): return true
        default: break
        }
        let a = lhs.task.task.priority?.rawValue ?? 0
        let b = rhs.task.task.priority?.rawValue ?? 0
        if a != b { return a > b }
        if lhs.task.notePath != rhs.task.notePath { return lhs.task.notePath < rhs.task.notePath }
        return lhs.task.line < rhs.task.line
    }
}

extension ViewDefinition {
    /// Evaluates a kanban of notes (`items: notes`) over notes. Pure.
    public func evaluateKanban(notes: [ViewNote], context: ViewContext) -> KanbanBoard {
        guard case .kanban(let layout) = layout, case .property(let key) = layout.by else {
            return KanbanBoard(layout: KanbanLayout(items: .notes, by: .state), lanes: [], context: context)
        }
        var selected = notes.filter { note in
            filters.allMatch(context: context) { note.value(of: $0, context: context) }
        }
        if sort.isEmpty {
            selected.sort { lhs, rhs in Self.noteCardOrder(lhs, rhs) }
        } else {
            selected = ViewOrdering.sorted(selected, by: sort) { $0.value(of: $1, context: context) }
        }
        if let limit { selected = Array(selected.prefix(max(limit, 0))) }

        var cards: [(lane: String?, card: KanbanCard)] = []
        for note in selected {
            let value = note.value(of: key, context: context)
            var lane: String?
            switch value {
            case .list: lane = nil
            default: lane = value.isEmpty ? nil : value.displayText
            }
            var due: ViewDate?
            if case .date(let date)? = note.properties["due"] { due = date }
            let priority = Self.priority(of: note)
            cards.append(
                (
                    lane,
                    KanbanCard(
                        id: note.path, noteID: note.id, notePath: note.path, title: note.title,
                        due: due, priority: priority, tags: note.tags, line: nil, taskState: nil, taskSource: nil,
                        laneValue: value)
                ))
        }
        return KanbanBoard(layout: layout, lanes: Self.lanes(of: cards, layout: layout), context: context)
    }

    /// Evaluates a kanban of tasks (`items: tasks`) over the tasks of the notes of the source. Pure.
    func evaluateKanban(tasks: [TaskRecord], context: ViewContext) -> KanbanBoard {
        guard case .kanban(let layout) = layout else {
            return KanbanBoard(layout: KanbanLayout(items: .tasks, by: .state), lanes: [], context: context)
        }
        var selected = tasks.filter { record in filters.allMatch(context: context) { record.value(of: $0) } }
        // Only tasks of a displayed lane count for the limit; the others would take the place of visible cards.
        selected = selected.filter { Self.lane(of: $0, layout: layout) != nil }
        if sort.isEmpty {
            selected.sort(by: TaskRecord.defaultOrder)
        } else {
            selected = ViewOrdering.sorted(selected, by: sort) { $0.value(of: $1) }
        }
        if let limit { selected = Array(selected.prefix(max(limit, 0))) }

        var cards: [(lane: String?, card: KanbanCard)] = []
        for record in selected {
            let item = record.task.task
            let lane = Self.lane(of: record, layout: layout)
            guard lane != nil else { continue }
            cards.append(
                (
                    lane,
                    KanbanCard(
                        id: record.task.id, noteID: record.task.noteID, notePath: record.task.notePath,
                        title: item.text, due: record.value(of: "due").dateValue, priority: item.priority,
                        tags: item.tags, line: record.task.line, taskState: item.state, taskSource: item.source,
                        laneValue: .empty)
                ))
        }
        return KanbanBoard(layout: layout, lanes: Self.lanes(of: cards, layout: layout), context: context)
    }

    /// The lane of a task card, nil when the board does not show it.
    private static func lane(of record: TaskRecord, layout: KanbanLayout) -> String? {
        let item = record.task.task
        switch layout.by {
        case .state:
            let state = TaskStateName(item.state).rawValue
            let shown = layout.lanes.isEmpty ? ["open", "in-progress", "done"] : layout.lanes.map { $0.lowercased() }
            return shown.contains { fold($0) == fold(state) } ? state : nil
        case .tag:
            let own = Set(item.tags.map(fold))
            return layout.lanes.first { own.contains(fold($0)) }
        case .property:
            return nil
        }
    }

    private static func fold(_ text: String) -> String { text.precomposedStringWithCanonicalMapping.lowercased() }

    /// The priority of a note: a whole number 1...3 in the `priority` property, otherwise none. Never traps.
    private static func priority(of note: ViewNote) -> TaskPriority? {
        guard case .number(let number)? = note.properties["priority"], number.isFinite, number == number.rounded(),
            let level = Int(exactly: number)
        else { return nil }
        return TaskPriority(rawValue: level)
    }

    /// Due date, priority (`3` first), title, path.
    private static func noteCardOrder(_ lhs: ViewNote, _ rhs: ViewNote) -> Bool {
        func due(_ note: ViewNote) -> ViewDate? {
            if case .date(let date)? = note.properties["due"] { return date }
            return nil
        }
        func priority(_ note: ViewNote) -> Int { Self.priority(of: note)?.rawValue ?? 0 }
        switch (due(lhs), due(rhs)) {
        case (let a?, let b?) where a != b: return a < b
        case (nil, _?): return false
        case (_?, nil): return true
        default: break
        }
        if priority(lhs) != priority(rhs) { return priority(lhs) > priority(rhs) }
        let titles = ViewValue.compareText(lhs.title, rhs.title)
        if titles != 0 { return titles < 0 }
        return lhs.path < rhs.path
    }

    /// The lanes: those of the definition in its order (also when empty), then the other values found in order of
    /// the text, then the lane without a value if it has cards. The cards keep the order they came in.
    private static func lanes(of cards: [(lane: String?, card: KanbanCard)], layout: KanbanLayout) -> [KanbanLane] {
        var ids: [String] = []
        switch layout.by {
        case .state:
            ids = layout.lanes.isEmpty ? ["open", "in-progress", "done"] : layout.lanes.map { $0.lowercased() }
        case .tag:
            ids = layout.lanes
        case .property:
            ids = layout.lanes
            var extra: [String] = []
            for entry in cards {
                guard let lane = entry.lane else { continue }
                if !(ids + extra).contains(where: { fold($0) == fold(lane) }) { extra.append(lane) }
            }
            ids += extra.sorted { ViewValue.compareText($0, $1) < 0 }
        }
        var result = ids.map { id in
            KanbanLane(
                id: id,
                cards: cards.filter { $0.lane.map { fold($0) == fold(id) } ?? false }.map(\.card), limit: layout.wip)
        }
        let without = cards.filter { $0.lane == nil }.map(\.card)
        if !without.isEmpty { result.append(KanbanLane(id: nil, cards: without, limit: layout.wip)) }
        return result
    }
}

extension ViewValue {
    var dateValue: ViewDate? {
        if case .date(let date) = self { return date }
        return nil
    }
}
