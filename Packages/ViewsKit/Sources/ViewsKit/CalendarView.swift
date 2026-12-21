import Foundation
import IndexKit
import TasksKit
import VaultKit

/// The days a calendar shows.
public typealias CalendarRange = ClosedRange<TaskDate>

/// A task in the calendar, or a preview of a later occurrence of a recurring task.
public struct CalendarEntry: Sendable, Hashable {
    /// The identity of the task (docs/07); a preview has `#<n>` appended.
    public var id: String
    public var noteID: UUID
    public var notePath: String
    public var line: Int
    public var text: String
    public var state: TaskState
    public var due: TaskDue?
    public var priority: TaskPriority?
    public var tags: [String]
    /// A future occurrence of a recurring task (shown grey, docs/18): the file has one line, which cannot be moved
    /// from here.
    public var isPreview: Bool
    var taskSource: String
}

public struct CalendarDay: Sendable, Hashable {
    public var date: TaskDate
    /// Tasks without a time, by priority.
    public var allDay: [CalendarEntry]
    /// Tasks with a time, by time.
    public var timed: [CalendarEntry]
    /// The path of the daily note of the day, if there is one (the dot, docs/18).
    public var dailyNote: String?
    public var isToday: Bool

    public var entries: [CalendarEntry] { allDay + timed }
}

/// The calendar of tasks (docs/18) for a range of days, with the tasks that have no date.
public struct CalendarModel: Sendable, Hashable {
    public var range: ClosedRange<TaskDate>
    /// Every day of `range`, also those without tasks.
    public var days: [CalendarDay]
    /// Open and in-progress tasks without a due date ("Bez termínu"); dropping one on a day gives it a date.
    public var undated: [CalendarEntry]

    public func day(_ date: TaskDate) -> CalendarDay? { days.first { $0.date == date } }

    /// The calendar without done and cancelled tasks (the default of the calendar, docs/18).
    public func hidingFinished() -> CalendarModel {
        func open(_ entries: [CalendarEntry]) -> [CalendarEntry] {
            entries.filter { $0.state != .done && $0.state != .cancelled }
        }
        var result = self
        result.days = days.map { day in
            var day = day
            day.allDay = open(day.allDay)
            day.timed = open(day.timed)
            return day
        }
        result.undated = open(undated)
        return result
    }

    private var allEntries: [CalendarEntry] { days.flatMap(\.entries) + undated }

    /// The edit that gives a task a due date (a task from "Bez termínu" gets one) or changes it; `nil` removes it.
    /// Nothing is written: pass the edit to a ``ViewEditor``.
    public func edit(movingEntry id: String, to due: TaskDue?) throws -> ViewEdit {
        guard let entry = allEntries.first(where: { $0.id == id }) else { throw ViewEditError.unknownCard(id) }
        guard !entry.isPreview else { throw ViewEditError.previewNotEditable }
        return .updateTask(
            notePath: entry.notePath, line: entry.line, expectedSource: entry.taskSource, change: .setDue(due))
    }

    /// Moves a task to another day and keeps its time (a task without a date gets no time).
    public func edit(movingEntry id: String, toDay day: TaskDate) throws -> ViewEdit {
        let time = allEntries.first { $0.id == id }?.due?.time
        return try edit(movingEntry: id, to: TaskDue(date: day, time: time))
    }

    /// The daily notes among `notes`: those named `YYYY-MM-DD.md`, in `folder` and below it (anywhere for nil).
    public static func dailyNotes(in notes: [IndexedNote], folder: String?) -> [TaskDate: String] {
        var result: [TaskDate: String] = [:]
        let prefix = folder.map { $0.precomposedStringWithCanonicalMapping + "/" }
        for note in notes.sorted(by: { $0.path < $1.path }) {
            if let prefix, !note.path.precomposedStringWithCanonicalMapping.hasPrefix(prefix) { continue }
            let name = VaultPath.name(of: note.path)
            guard name.hasSuffix(".md"), let date = TaskDate(String(name.dropLast(3))) else { continue }
            if result[date] == nil { result[date] = note.path }
        }
        return result
    }
}

extension ViewDefinition {
    /// Evaluates the calendar over tasks. Pure. The most days a calendar holds is 1000 (about three years).
    func evaluateCalendar(
        tasks: [TaskRecord], range: ClosedRange<TaskDate>, dailyNotes: [TaskDate: String], context: ViewContext
    ) -> CalendarModel {
        let selected = tasks.filter { record in filters.allMatch(context: context) { record.value(of: $0) } }
        var dates: [TaskDate] = []
        var cursor = range.lowerBound
        while cursor <= range.upperBound, dates.count < 1000 {
            dates.append(cursor)
            guard let next = cursor.adding(days: 1) else { break }
            cursor = next
        }
        var byDay: [TaskDate: [CalendarEntry]] = [:]
        var undated: [CalendarEntry] = []
        for record in selected.sorted(by: TaskRecord.defaultOrder) {
            let task = record.task.task
            let entry = CalendarEntry(
                id: record.task.id, noteID: record.task.noteID, notePath: record.task.notePath, line: record.task.line,
                text: task.text, state: task.state, due: task.due, priority: task.priority, tags: task.tags,
                isPreview: false, taskSource: task.source)
            guard let due = task.due else {
                if task.state == .open || task.state == .inProgress { undated.append(entry) }
                continue
            }
            if range.contains(due.date) { byDay[due.date, default: []].append(entry) }
            guard let recurrence = task.recurrence, task.state == .open || task.state == .inProgress else { continue }
            // Later occurrences are only a preview; the series is counted from the due date, as when completing
            // (`after done` as if each occurrence were done on its due date), and stops at its end (`until`, `<N>x`).
            // A counted (`<N>x`) or `after done` series is walked from today: the occurrences before the range decide
            // which ones are in it. At most 400 previews are shown; the walk itself is bounded separately.
            let walked = recurrence.remaining != nil || recurrence.afterDone
            var floor = max(context.today, due.date.adding(days: 1) ?? due.date)
            if !walked { floor = max(floor, range.lowerBound) }
            var number = 1
            var shown = 0
            // An overdue `after done` task counts from today, the day completing it now would be on.
            var base = recurrence.afterDone ? max(due.date, context.today) : due.date
            while shown < 400, number <= 20_000 {
                guard let next = recurrence.nextOccurrence(after: base, notBefore: floor), next <= range.upperBound,
                    recurrence.allows(number, at: next)
                else { break }
                if recurrence.afterDone { base = next }
                if next >= range.lowerBound {
                    var preview = entry
                    preview.id = "\(entry.id)#\(number)"
                    preview.due = TaskDue(date: next, time: due.time)
                    preview.isPreview = true
                    byDay[next, default: []].append(preview)
                    shown += 1
                }
                number += 1
                guard let after = next.adding(days: 1) else { break }
                floor = after
            }
        }
        let days = dates.map { date -> CalendarDay in
            let entries = byDay[date] ?? []
            return CalendarDay(
                date: date, allDay: entries.filter { $0.due?.time == nil },
                timed: entries.filter { $0.due?.time != nil }.enumerated().sorted { lhs, rhs in
                    let a = lhs.element.due?.time
                    let b = rhs.element.due?.time
                    return a == b
                        ? lhs.offset < rhs.offset
                        : (a ?? TaskTime(hour: 0, minute: 0)!) < (b ?? TaskTime(hour: 0, minute: 0)!)
                }.map(\.element),
                dailyNote: dailyNotes[date], isToday: date == context.today)
        }
        return CalendarModel(range: range, days: days, undated: undated)
    }
}
