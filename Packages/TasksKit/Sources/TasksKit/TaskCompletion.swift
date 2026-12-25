import Foundation

/// Result of completing a recurring task, see `TaskItem.completeRecurring(in:line:today:)`.
public struct TaskCompletion: Sendable, Hashable {
    /// The whole new note text.
    public let text: String
    /// 0-based line of the new open occurrence (the line the task was on before).
    public let openLine: Int
    /// 0-based line of the completed occurrence (it keeps the identity of the original task, docs/07).
    public let completedLine: Int
    /// The due date of the new occurrence.
    public let nextDue: TaskDue
}

extension TaskItem {
    /// The due date of the occurrence that completing this task on `day` inserts (docs/07, "Opakování"): counted
    /// from the due date (from `day` with `after done` or without a due date), never before `day`, with the time of
    /// the due date. Nil when the task does not repeat, the series ends (`until`, `1x`) or the date would be outside
    /// the years 1...9999.
    public func nextDue(completedOn day: TaskDate) -> TaskDue? { next(completedOn: day)?.due }

    /// `nextDue(completedOn:)` and the recurrence of that occurrence (`<N>x` counted down).
    /// `reminded`: the occurrence a reminder was about; it counts as done, so the next one comes after it.
    func next(completedOn day: TaskDate, reminded: TaskDate? = nil) -> (due: TaskDue, recurrence: TaskRecurrence)? {
        guard let recurrence else { return nil }
        let base = recurrence.afterDone ? day : due?.date ?? day
        let floor = max(day, reminded?.adding(days: 1) ?? day)
        guard let date = recurrence.nextOccurrence(after: base, notBefore: floor), recurrence.allows(1, at: date)
        else { return nil }
        return (TaskDue(date: date, time: due?.time), recurrence.advanced(by: 1))
    }

    /// Completes a recurring task on `line` (0-based) of `text` (docs/07, "Opakování"): the line becomes done
    /// (`[x]` and `done:<today>`, the old due date stays as history) and a new open line with the same text,
    /// tags, priority and recurrence and the next due date is inserted **above** it.
    ///
    /// - The next due date is counted from the original due date (see
    ///   `TaskRecurrence.nextOccurrence(after:notBefore:)`) and is never before `today`: when the series is behind,
    ///   it jumps to the first occurrence that is today or later, so no run of missed tasks appears. The time of
    ///   the due date is kept as written (it is a wall-clock time without a time zone, so DST changes and a change
    ///   of the time zone do not move it). A task without a due date, or with `after done`, gets one counted from
    ///   `today` (`nextDue(completedOn:)`). The new line has `<N>x` one lower.
    /// - The new line is a copy of the original: the same indentation, blockquote prefix, bullet and line ending
    ///   (a last line without a line ending gets the ending of the previous line, or `\n`). It is open (`[ ]`),
    ///   has no `done:`, no block ID (it stays with the completed line) and no `%%` comment that is closed only on a
    ///   later line (the opener stays with the completed line, so the lines that are comments stay the same).
    /// - Subtasks and the text under the task stay where they were, i.e. under the completed line. Every other
    ///   character of the note is unchanged.
    ///
    /// Returns nil, and changes nothing, when `line` is out of range, the line is not a task (including a task
    /// in a code block, a comment or a quote that is code), the task is not open, in progress or postponed, it has no
    /// recurrence, the series ends (`until` is passed, `1x`: the caller completes it as a plain task), the next date
    /// would be outside the years 1...9999, or no copy of the line can be inserted without changing which lines of
    /// the note are tasks, comments or code, or without losing its due date or recurrence (checked by parsing the
    /// result; as a last resort the copy loses its one unmatched `%%`).
    public static func completeRecurring(
        in text: String, line: Int, today: TaskDate, reminded: TaskDate? = nil
    ) -> TaskCompletion? {
        guard line >= 0 else { return nil }
        let lines = splitLines(text)
        guard line < lines.count, let task = parseAll(in: text).first(where: { $0.lineNumber == line }),
            [.open, .inProgress, .postponed].contains(task.state),
            let next = task.next(completedOn: today, reminded: reminded)
        else { return nil }
        let nextDue = next.due

        var completed = task
        completed.setState(.done)
        completed.setDone(today)  // also replaces a stale `done:` on an open line

        var reopened = task
        reopened.setState(.open)  // removes `done:`
        reopened.removeOpenComment()
        reopened.setDue(nextDue)
        reopened.setRecurrence(next.recurrence)
        reopened.removeBlockID()
        var ending = task.lineEnding
        if ending.isEmpty { ending = line > 0 ? lines[line - 1].ending : "\n" }

        // The occurrence is already right above (a reopened task completed again): it is not inserted twice.
        let above = line > 0 ? parseAll(in: text).first(where: { $0.lineNumber == line - 1 }) : nil
        if let above, above.state == .open, matchesOccurrence(above, reopened) {
            guard let result = edit(in: text, line: line, { $0 = completed }) else { return nil }
            return TaskCompletion(text: result, openLine: line - 1, completedLine: line, nextDue: nextDue)
        }

        func assemble(_ open: TaskItem) -> String {
            var result = String.UnicodeScalarView()
            for (number, original) in lines.enumerated() {
                if number == line {
                    result.append(contentsOf: (open.source + ending).unicodeScalars)
                    result.append(contentsOf: completed.rendered.unicodeScalars)
                } else {
                    result.append(contentsOf: original.content)
                    result.append(contentsOf: original.ending.unicodeScalars)
                }
            }
            return String(result)
        }

        // The copy must not change which lines the note treats as comments or code. An unmatched `%%` in the
        // copy would pair with the one on the completed line, so if the check fails, the unmatched one is left out of the copy.
        let before = parseAll(in: text)
        var candidates = [reopened]
        var stripped = reopened
        stripped.removeUnmatchedCommentMarker()
        if stripped.source != reopened.source { candidates.append(stripped) }
        for candidate in candidates {
            let result = assemble(candidate)
            if keepsStructure(before: before, after: parseAll(in: result), task: task, next: next) {
                return TaskCompletion(text: result, openLine: line, completedLine: line + 1, nextDue: nextDue)
            }
        }
        return nil
    }

    /// Reopens a done recurring task on `line` (0-based) of `text` (docs/07, "Opakování"): the undo of
    /// ``completeRecurring(in:line:today:)``. The line gets `state` (open or in progress) and loses `done:`, and
    /// the open occurrence that the completion inserted right above it is removed, so completing and reopening
    /// again and again never leaves more than one following occurrence.
    ///
    /// The occurrence is removed only when it is exactly what the completion would insert now: the same indentation,
    /// text and tokens, open, no `done:` and no block ID, and the due date that follows the due date of this task
    /// (counted from its `done:` date, or from `today` when it has none). A line that was edited, moved or
    /// completed meanwhile stays. The task keeps its place and line ending; subtasks and text below stay.
    ///
    /// Returns nil, and changes nothing, when `line` is not a done task with a recurrence, `state` is not open or
    /// in progress, or there is no such occurrence above it (then the plain edit of the state applies).
    public static func reopenRecurring(in text: String, line: Int, to state: TaskState, today: TaskDate) -> String? {
        guard state == .open || state == .inProgress, line > 0 else { return nil }
        let tasks = parseAll(in: text)
        guard let task = tasks.first(where: { $0.lineNumber == line }), task.state == .done,
            let above = tasks.first(where: { $0.lineNumber == line - 1 }), above.state == .open
        else { return nil }
        // Completed by hand, or with the reminder of the day it was done, which skips that day as well.
        let done = task.completedOn ?? today
        let inserted = [nil, done].contains { reminded in
            guard let next = task.next(completedOn: done, reminded: reminded) else { return false }
            var expected = task
            expected.setState(.open)
            expected.removeOpenComment()
            expected.setDue(next.due)
            expected.setRecurrence(next.recurrence)
            expected.removeBlockID()
            return matchesOccurrence(above, expected)
        }
        guard inserted,
            let reopened = edit(in: text, line: line, { $0.setState(state, completedOn: nil) })
        else { return nil }
        let lines = splitLines(reopened)
        var result = String.UnicodeScalarView()
        for (number, original) in lines.enumerated() where number != line - 1 {
            result.append(contentsOf: original.content)
            result.append(contentsOf: original.ending.unicodeScalars)
        }
        let output = String(result)
        guard parseAll(in: output).count == tasks.count - 1 else { return nil }
        return output
    }

    /// Whether `line` is the open occurrence that completing the task would insert (`expected`), also in the form
    /// without the one unmatched `%%` that the insertion may drop.
    private static func matchesOccurrence(_ line: TaskItem, _ expected: TaskItem) -> Bool {
        if line.source == expected.source { return true }
        var stripped = expected
        stripped.removeUnmatchedCommentMarker()
        return stripped.source != expected.source && line.source == stripped.source
    }

    /// True when `after` (tasks of the new note) is `before` with the task on `line` completed and a new open task
    /// above it: every other task is on its shifted line with the same source, nothing appeared or disappeared.
    private static func keepsStructure(
        before: [TaskItem], after: [TaskItem], task: TaskItem, next: (due: TaskDue, recurrence: TaskRecurrence)
    ) -> Bool {
        let line = task.lineNumber
        guard after.count == before.count + 1 else { return false }
        var byLine: [Int: TaskItem] = [:]
        for task in after { byLine[task.lineNumber] = task }
        guard byLine.count == after.count, let open = byLine[line], open.state == .open,
            byLine[line + 1]?.state == .done
        else { return false }
        // the series must go on: the new line has the next due date and the same recurrence, priority and tags
        guard open.due == next.due, open.recurrence == next.recurrence, open.priority == task.priority,
            open.tags == task.tags
        else { return false }
        for other in before where other.lineNumber != line {
            let shifted = other.lineNumber < line ? other.lineNumber : other.lineNumber + 1
            guard byLine[shifted]?.source == other.source else { return false }
        }
        return true
    }
}
