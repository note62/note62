import Foundation
import TasksKit

/// What a property had when the user started to edit it. An edit made on stale data is refused (``ViewEditError/stale(_:)``)
/// instead of overwriting a change made meanwhile.
public enum PropertyExpectation: Sendable, Hashable {
    /// Whatever is there.
    case any
    /// This value; ``ViewValue/empty`` means no key or an empty one.
    case value(ViewValue)
}

/// A change to a task line made from a view; the line is edited with the functions of `TasksKit`, so it stays a
/// valid task and the rest of it is untouched.
public enum TaskChange: Sendable, Hashable {
    /// The new state. `done` adds `done:` with today's date; completing a recurring task works as in docs/07 (a
    /// new open line with the next date is added above).
    case setState(TaskState, today: TaskDate)
    case setDue(TaskDue?)
    case setPriority(TaskPriority?)
    /// Sets, replaces or (nil) removes the repeat token (`every week`); the rest of the line stays.
    case setRecurrence(TaskRecurrence?)
    /// The date picker with its Repeat row: sets or (nil) removes the due date and the repeat in one edit
    /// (`TaskItem.setDue`, `TaskItem.setRecurrence`).
    case setSchedule(due: TaskDue?, recurrence: TaskRecurrence?)
    /// Replaces the text of the task (what ``TaskItem/text`` holds) by this one; the tokens (due date, priority,
    /// repeat, `done:`, block ID) stay where they are. Refused when the new text would change anything but the text.
    case setText(String)
    /// The lane tags of a tag board: removes every tag of `lanes` the task has and adds `tag` (nil: only removes).
    case setLaneTag(lanes: [String], tag: String?)
}

/// A change a view makes to a file (docs/18: the source of truth is always the Markdown file).
public enum ViewEdit: Sendable, Hashable {
    /// Sets (or with a nil value removes) a top level key of the frontmatter of a note. A note without a
    /// frontmatter gets one.
    case setProperty(notePath: String, key: String, value: ViewValue?, expected: PropertyExpectation)
    /// Changes the task on a line. `expectedSource` is the line as the view saw it (`IndexedTask.task.source`):
    /// if lines were added or removed meanwhile the task is searched by its text, and if it is not found, or not
    /// unique, the edit is refused.
    case updateTask(notePath: String, line: Int, expectedSource: String, change: TaskChange)

    public var notePath: String {
        switch self {
        case .setProperty(let path, _, _, _): path
        case .updateTask(let path, _, _, _): path
        }
    }
}

public enum ViewEditError: Error, Sendable, Hashable {
    /// The frontmatter is not valid YAML; nothing is written.
    case invalidFrontmatter(message: String, line: Int, column: Int)
    /// The key is empty or cannot be a key of the frontmatter.
    case invalidKey(String)
    /// The value is nested (a map, or a list holding one); a view edits only text, numbers, dates, booleans, links
    /// and lists of them.
    case structuredValue(key: String)
    /// The value cannot be written so that it reads back as the same value (for example NaN).
    case cannotRepresent(key: String)
    /// The file changed since the view was made.
    case stale(String)
    case taskNotFound(path: String, line: Int)
    /// The note is being encrypted: a write now would be lost with the plain file, so nothing is written.
    case noteBeingLocked(path: String)
    /// A task line that cannot be changed that way (for example a tag next to an unclosed comment).
    case taskEditFailed(String)
    /// A preview of a later occurrence of a recurring task is not a line of the file.
    case previewNotEditable
    case unknownCard(String)
    case unknownLane(String)
}

/// The result of one applied ``ViewEdit``.
public struct ViewEditOutcome: Sendable {
    public var edit: ViewEdit
    /// What happened: the file was changed, nothing had to change, or the edit failed (nothing of the note was
    /// written for it).
    public var result: Result<Bool, any Error>
}
