import EditorKit
import Foundation
import PreviewKit
import TasksKit
import ViewsKit

/// Priority, repeat and due date in the context menu of the preview (docs/04, "Kontextové menu"): what the task has
/// now, and the ``TaskChange`` a choice makes. Pure functions of the task and of today's date.
enum PreviewTaskMenuModel {
    static func details(of task: TaskItem, today: TaskDate) -> PreviewTaskDetails {
        // The Repeat menu of a task row (docs/07): the quick choice it has, or the text of a repeat written by hand.
        let menu = RecurrenceMenuState(task.recurrence)
        let recurrence = menu.handWritten == nil ? PreviewTaskRecurrence(rawValue: "\(menu.current)") ?? .none : .none
        return PreviewTaskDetails(
            priority: priority(task.priority), recurrence: recurrence,
            customRecurrence: menu.handWritten.map { RecurrenceLabel.text(for: $0) },
            due: due(of: task, today: today))
    }

    static func change(_ change: PreviewTaskChange, of task: TaskItem, today: TaskDate) -> TaskChange {
        switch change {
        case .priority(let value):
            return .setPriority(taskPriority(value))
        case .recurrence(let value):
            // "Custom…" opens the editor (`editRecurrenceOf`) and changes nothing here.
            guard let choice = RecurrenceQuickChoice.allCases.first(where: { "\($0)" == value.rawValue }),
                choice != .custom
            else { return .setRecurrence(task.recurrence) }
            return .setRecurrence(choice.recurrence)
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

    /// "Custom…" of the repeat in the menu (Mac): the window opens the date picker of the task with the recurrence
    /// editor (`editSchedule`); its choice is written as one edit of the due date and the repeat.
    public func preview(_ preview: PreviewController, editRecurrenceOf task: PreviewTaskTarget, at point: CGPoint) {
        guard let found = menuTask(task), let editSchedule else { return }
        let request = TaskScheduleRequest(task: found.task, point: point) { [weak self] value in
            guard let today = TaskDate(Date(), in: .current) else { return }
            let change: TaskChange
            if let value {
                let due = RecurrenceMenuState.due(for: value, replacing: found.task.due, today: today)
                change = .setSchedule(due: due, recurrence: value.recurrence)
            } else {
                change = .setDue(nil)
            }
            // Like the menu: a refused change (the note changed meanwhile) leaves everything as it was.
            _ = try? self?.session?.editTask(
                inNote: found.path, line: found.line, source: found.task.source, change: change)
        }
        editSchedule(request)
    }
}

/// The date picker of a task to open over the preview with its recurrence editor ("Custom…" of the Repeat menu of
/// a ```` ```tasks ```` block or of a task of the note): the task, the point of the web view, and what writes
/// the choice (nil: "Remove date", the repeat stays).
public struct TaskScheduleRequest {
    public let task: TaskItem
    public let point: CGPoint
    public let apply: @MainActor (DatePickerValue?) -> Void
}
