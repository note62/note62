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
    /// Completes a recurring task on `line` (0-based) of `text` (docs/07, "Opakování"): the line becomes done
    /// (`[x]` and `done:<today>`, the old due date stays as history) and a new open line with the same text,
    /// tags, priority and recurrence and the next due date is inserted **above** it.
    ///
    /// - The next due date is counted from the original due date (see
    ///   `TaskRecurrence.nextOccurrence(after:notBefore:)`) and is never before `today`: when the series is behind,
    ///   it jumps to the first occurrence that is today or later, so no run of missed tasks appears. The time of
    ///   the due date is kept as written (it is a wall-clock time without a time zone, so DST changes and a change
    ///   of the time zone do not move it). A task without a due date gets one counted from `today`.
    /// - The new line is a copy of the original: the same indentation, blockquote prefix, bullet and line ending
    ///   (a last line without a line ending gets the ending of the previous line, or `\n`). It is open (`[ ]`),
    ///   has no `done:`, no block ID (it stays with the completed line) and no `%%` comment that is closed only on a
    ///   later line (the opener stays with the completed line, so the lines that are comments stay the same).
    /// - Subtasks and the text under the task stay where they were, i.e. under the completed line. Every other
    ///   character of the note is unchanged.
    ///
    /// Returns nil, and changes nothing, when `line` is out of range, the line is not a task (including a task
    /// in a code block, a comment or a quote that is code), the task is not open or in progress, it has no
    /// recurrence, the next date would be outside the years 1...9999, or no copy of the line can be inserted without
    /// changing which lines of the note are tasks, comments or code, or without losing its due date or recurrence
    /// (checked by parsing the result; as a last resort the copy loses its one unmatched `%%`).
    public static func completeRecurring(in text: String, line: Int, today: TaskDate) -> TaskCompletion? {
        guard line >= 0 else { return nil }
        let lines = splitLines(text)
        guard line < lines.count, let task = parseAll(in: text).first(where: { $0.lineNumber == line }),
            let recurrence = task.recurrence, task.state == .open || task.state == .inProgress,
            let next = recurrence.nextOccurrence(after: task.due?.date ?? today, notBefore: today)
        else { return nil }
        let nextDue = TaskDue(date: next, time: task.due?.time)

        var completed = task
        completed.setState(.done)
        completed.setDone(today)  // also replaces a stale `done:` on an open line

        var reopened = task
        reopened.setState(.open)  // removes `done:`
        reopened.removeOpenComment()
        reopened.setDue(nextDue)
        reopened.removeBlockID()
        var ending = task.lineEnding
        if ending.isEmpty { ending = line > 0 ? lines[line - 1].ending : "\n" }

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
            if keepsStructure(before: before, after: parseAll(in: result), task: task, nextDue: nextDue) {
                return TaskCompletion(text: result, openLine: line, completedLine: line + 1, nextDue: nextDue)
            }
        }
        return nil
    }

    /// True when `after` (tasks of the new note) is `before` with the task on `line` completed and a new open task
    /// above it: every other task is on its shifted line with the same source, nothing appeared or disappeared.
    private static func keepsStructure(
        before: [TaskItem], after: [TaskItem], task: TaskItem, nextDue: TaskDue
    ) -> Bool {
        let line = task.lineNumber
        guard after.count == before.count + 1 else { return false }
        var byLine: [Int: TaskItem] = [:]
        for task in after { byLine[task.lineNumber] = task }
        guard byLine.count == after.count, let open = byLine[line], open.state == .open,
            byLine[line + 1]?.state == .done
        else { return false }
        // the series must go on: the new line has the next due date and the same recurrence, priority and tags
        guard open.due == nextDue, open.recurrence == task.recurrence, open.priority == task.priority,
            open.tags == task.tags
        else { return false }
        for other in before where other.lineNumber != line {
            let shifted = other.lineNumber < line ? other.lineNumber : other.lineNumber + 1
            guard byLine[shifted]?.source == other.source else { return false }
        }
        return true
    }
}
