import EditorKit
import Foundation
import PreviewKit
import TasksKit
import ViewsKit

/// Priority, repeat and due date in the context menu of the preview (docs/04, "Kontextové menu"): what the task has
/// now, and the ``TaskChange`` a choice makes. Pure functions of the task and of today's date.
enum PreviewTaskMenuModel {
    static func details(of task: TaskItem, today: TaskDate) -> PreviewTaskDetails {
        var custom: String?
        var recurrence = PreviewTaskRecurrence.none
        if let value = task.recurrence {
            if value.isPreset, case .interval(_, let unit) = value.rule {
                recurrence = PreviewTaskRecurrence(rawValue: unit.rawValue) ?? .none
            } else {
                custom = RecurrenceLabel.text(for: value)
            }
        }
        return PreviewTaskDetails(
            priority: priority(task.priority), recurrence: recurrence, customRecurrence: custom,
            due: due(of: task, today: today))
    }

    static func change(_ change: PreviewTaskChange, of task: TaskItem, today: TaskDate) -> TaskChange {
        switch change {
        case .priority(let value):
            return .setPriority(taskPriority(value))
        case .recurrence(let value):
            guard value != .none, let unit = TaskRecurrence.Unit(rawValue: value.rawValue) else {
                return .setRecurrence(nil)
            }
            return .setRecurrence(.interval(count: 1, unit: unit))
        case .due(let value):
            let offset: Int
            switch value {
            case .none: return .setDue(nil)
            case .today: offset = 0
            case .tomorrow: offset = 1
            case .nextWeek: offset = 7
            }
            // The time of the day stays, as with a swipe to tomorrow.
            guard let date = today.adding(days: offset) else { return .setDue(task.due) }
            return .setDue(TaskDue(date: date, time: task.due?.time))
        }
    }

    /// The task a ```` ```tasks ```` block showed (its line and the text of the line) in the note as it is now: on
    /// the same line, else the only task with that line. nil when it is gone or not unambiguous.
    static func locate(line: Int, source: String, in text: String) -> TaskItem? {
        let tasks = TaskItem.parseAll(in: text)
        if let task = tasks.first(where: { $0.lineNumber == line && $0.source == source }) { return task }
        let same = tasks.filter { $0.source == source }
        return same.count == 1 ? same[0] : nil
    }

    private static func priority(_ value: TaskPriority?) -> PreviewTaskPriority {
        switch value {
        case nil: .none
        case .low: .low
        case .medium: .medium
        case .high: .high
        }
    }

    private static func taskPriority(_ value: PreviewTaskPriority) -> TaskPriority? {
        switch value {
        case .none: nil
        case .low: .low
        case .medium: .medium
        case .high: .high
        }
    }

    private static func due(of task: TaskItem, today: TaskDate) -> PreviewTaskDue? {
        guard let due = task.due else { return PreviewTaskDue.none }
        let choices: [(PreviewTaskDue, Int)] = [(.today, 0), (.tomorrow, 1), (.nextWeek, 7)]
        return choices.first { today.adding(days: $0.1) == due.date }?.0
    }
}

/// The task a menu target is about, and where it is.
struct PreviewMenuTask {
    var path: String
    var line: NoteLine
    var task: TaskItem
}

extension PreviewHost {
    /// The task a menu target is about: the line of the open note, or the line a ```` ```tasks ```` block showed.
    private func menuTask(_ target: PreviewTaskTarget) -> PreviewMenuTask? {
        switch target {
        case .line(let line):
            guard let note = session?.openNote,
                let task = TaskItem.parseAll(in: note.editor.text).first(where: { $0.lineNumber == line })
            else { return nil }
            return PreviewMenuTask(path: note.path, line: .editor(EditorLine(line)), task: task)
        case .viewTask(let path, let line, let source):
            // Read in the context of the whole note: a line alone knows nothing of the link definitions of the note,
            // so it would read the tokens inside a reference link as the metadata of the task.
            // The line of the block is one of the file; the text may be the editor's.
            guard let session, let text = session.currentText(ofNote: path) else { return nil }
            let current = session.currentLine(DiskLine(line), ofNote: path)
            guard let found = PreviewTaskMenuModel.locate(line: current.rawValue, source: source, in: text) else {
                return nil
            }
            let foundLine: NoteLine =
                current.isDisk ? .disk(DiskLine(found.lineNumber)) : .editor(EditorLine(found.lineNumber))
            return PreviewMenuTask(path: path, line: foundLine, task: found)
        }
    }

    public func preview(_ preview: PreviewController, detailsOf task: PreviewTaskTarget) -> PreviewTaskDetails? {
        guard let today = TaskDate(Date(), in: .current), let found = menuTask(task) else { return nil }
        return PreviewTaskMenuModel.details(of: found.task, today: today)
    }

    public func preview(_ preview: PreviewController, change: PreviewTaskChange, of task: PreviewTaskTarget) {
        // Like the state: a refused change (the note changed since the menu opened) leaves everything as it was.
        guard let today = TaskDate(Date(), in: .current), let found = menuTask(task) else { return }
        let edit = PreviewTaskMenuModel.change(change, of: found.task, today: today)
        _ = try? session?.editTask(inNote: found.path, line: found.line, source: found.task.source, change: edit)
    }
}
