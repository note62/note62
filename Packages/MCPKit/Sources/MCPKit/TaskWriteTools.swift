import Foundation
import IndexKit
import TasksKit
import VaultKit

// The task tools. Task lines are written and changed only through `TasksKit` (`TaskItem`), the way the app does it:
// `done:` with the date, the recurrence of a repeating task, tokens in their places.

// MARK: - add_task

func addTaskTool(_ writer: NoteWriter) -> MCPTool {
    MCPTool(
        name: "add_task", title: "Add a task",
        description:
            "Adds an open task (a checkbox line) to a note, at its end or at the end of a section. The note is "
            + "created when it does not exist (default 'Tasks.md' in the inbox folder). 'due' is 'YYYY-MM-DD' with "
            + "an optional time 'YYYY-MM-DD HH:MM'. A repeating task has its rule in 'text' (docs/07), e.g. 'every week', "
            + "'every 2 weeks on mon,thu', 'every weekday', 'every 3 months after done' (counted from the completion), "
            + "'every week until 2027-06-30' or 'every week 10x' (occurrences left).",
        inputSchema: objectSchema(
            [
                "text": [
                    "type": "string", "description": "The task, on one line, without the checkbox.", "minLength": 1,
                    "maxLength": 1000,
                ],
                "path": [
                    "type": "string", "description": "The note to add it to (default: 'Tasks.md' in the inbox folder).",
                ],
                "heading": ["type": "string", "description": "Add it at the end of the section under this heading."],
                "due": ["type": "string", "description": "Due date 'YYYY-MM-DD' or date and time 'YYYY-MM-DD HH:MM'."],
                "priority": ["type": "string", "enum": ["low", "medium", "high"]],
                "tags": ["type": "array", "items": ["type": "string"], "description": "Tags without '#'."],
            ], required: ["text"]),
        readOnly: false
    ) { arguments in
        try await writer.call(tool: "add_task", arguments) {
            try arguments.requireOnly(["text", "path", "heading", "due", "priority", "tags"])
            let line = try taskLine(arguments, writer)
            let argument =
                try arguments.string("path")
                ?? VaultPath.join(writer.vault.folder(for: .inbox) ?? writer.configuration.inboxFolder, "Tasks.md")
            let path = try writer.policy.notePath(argument)
            let heading = try arguments.string("heading")
            try writer.policy.allowed(path)
            if try writer.exists(path) {
                return try await writer.modify(tool: "add_task", path: path) { current in
                    var change = try appended(line, to: current, heading: heading)
                    change.summary = "added a task"
                    return change
                }
            }
            if heading != nil {
                throw ToolError("The note does not exist, so it has no heading to add the task under.")
            }
            return try await writer.create(
                tool: "add_task", path: path, text: line + "\n", summary: "created a note with a task")
        }
    }
}

/// The task line of the arguments, built and checked by `TasksKit`.
private func taskLine(_ arguments: ToolArguments, _ writer: NoteWriter) throws -> String {
    let text = (try arguments.requiredString("text")).trimmingCharacters(in: .whitespaces)
    guard !text.isEmpty, text.count <= 1000, !text.contains(where: { $0.isNewline }),
        !text.unicodeScalars.contains(where: { $0.value < 0x20 && $0 != "\t" })
    else { throw ToolError("'text' must be one line of 1 to 1000 characters.") }
    var source = "- [ ] " + text
    let tags = try arguments.stringArray("tags") ?? []
    guard tags.count <= 20 else { throw ToolError("At most 20 tags.") }
    for tag in tags {
        let cleaned = tag.hasPrefix("#") ? String(tag.dropFirst()) : tag
        guard !cleaned.isEmpty, cleaned.count <= 64,
            cleaned.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "_" || $0 == "-" || $0 == "/" })
        else { throw ToolError("Invalid tag '\(tag)': use letters, digits, '_', '-' and '/'.") }
        source += " #" + cleaned
    }
    guard var item = TaskItem.parse(line: source), item.state == .open else {
        throw ToolError("'text' cannot be written as a task.")
    }
    if let due = try arguments.string("due") { item.setDue(try parseDue(due)) }
    if let priority = try arguments.string("priority") { item.setPriority(try parsePriority(priority)) }
    guard TaskItem.parse(line: item.source)?.state == .open else {
        throw ToolError("'text' cannot be written as a task.")
    }
    return item.source
}

private func parseDue(_ text: String) throws -> TaskDue {
    let parts = text.split(separator: " ", omittingEmptySubsequences: true).map(String.init)
    guard (1...2).contains(parts.count), let date = TaskDate(parts[0]) else {
        throw ToolError("'due' must be 'YYYY-MM-DD' or 'YYYY-MM-DD HH:MM'.")
    }
    guard parts.count == 2 else { return TaskDue(date: date) }
    let clock = parts[1].split(separator: ":", omittingEmptySubsequences: false).map { Int($0) }
    guard clock.count == 2, let hour = clock[0], let minute = clock[1], let time = TaskTime(hour: hour, minute: minute)
    else { throw ToolError("'due' must be 'YYYY-MM-DD' or 'YYYY-MM-DD HH:MM'.") }
    return TaskDue(date: date, time: time)
}

private func parsePriority(_ name: String) throws -> TaskPriority? {
    switch name {
    case "low": .low
    case "medium": .medium
    case "high": .high
    case "none": nil
    default: throw ToolError("'priority' must be low, medium, high or none.")
    }
}

// MARK: - update_task

func updateTaskTool(_ writer: NoteWriter) -> MCPTool {
    MCPTool(
        name: "update_task", title: "Update a task",
        description:
            "Changes a task found with list_tasks: its state, due date or priority. Name it by 'id', or by 'path' "
            + "and 'line' (1-based); 'expected_text' (the 'text' of list_tasks) is then required, so a task that "
            + "moved is not mixed up with another. Completing a repeating task writes 'done:' and opens the next "
            + "occurrence, like the app does ('state' done cannot be combined with 'due' or 'priority' then). "
            + "If the task is not where it was, the call fails: list the tasks again.",
        inputSchema: objectSchema([
            "id": ["type": "string", "description": "The 'id' of the task from list_tasks."],
            "path": pathProperty,
            "line": ["type": "integer", "minimum": 1, "description": "1-based line of the task in the note."],
            "expected_text": ["type": "string", "description": "The text of the task, as list_tasks shows it."],
            "state": ["type": "string", "enum": ["open", "in-progress", "done", "cancelled", "postponed"]],
            "due": [
                "type": "string", "description": "New due date 'YYYY-MM-DD' or 'YYYY-MM-DD HH:MM'; 'none' removes it.",
            ],
            "priority": ["type": "string", "enum": ["low", "medium", "high", "none"]],
        ]),
        readOnly: false
    ) { arguments in
        try await writer.call(tool: "update_task", arguments) {
            try arguments.requireOnly(["id", "path", "line", "expected_text", "state", "due", "priority"])
            let notes = writer.configuration.notes
            let change = try TaskChange(arguments, notes)
            let target = try await taskTarget(arguments, writer)
            return try await writer.modify(tool: "update_task", path: target.path) { current in
                try change.apply(to: current, target: target)
            }
        }
    }
}

/// The task a call names: by `id`, or by `path`, `line` and `expected_text`.
private func taskTarget(_ arguments: ToolArguments, _ writer: NoteWriter) async throws -> TaskTarget {
    let notes = writer.configuration.notes
    if let id = try arguments.string("id") {
        if arguments.values["path"] != nil || arguments.values["line"] != nil {
            throw ToolError("Use either 'id', or 'path' and 'line'.")
        }
        guard let indexed = try await notes.index.task(id: id), writer.access.canReveal(indexed.notePath) else {
            throw ToolError("Task not found. List the tasks again.")
        }
        return TaskTarget(
            path: indexed.notePath, line: indexed.line,
            expectedText: try arguments.string("expected_text") ?? indexed.task.text,
            expectedDue: .some(indexed.task.due))
    }
    guard let path = try arguments.string("path"), let line = try arguments.int("line", in: 1...Int.max),
        let expected = try arguments.string("expected_text")
    else { throw ToolError("Give the 'id', or 'path', 'line' and 'expected_text'.") }
    return TaskTarget(path: try writer.policy.notePath(path), line: line - 1, expectedText: expected)
}

// MARK: - complete_task

func completeTaskTool(_ writer: NoteWriter) -> MCPTool {
    MCPTool(
        name: "complete_task", title: "Complete a task",
        description:
            "Shortcut for update_task with 'state' done: ticks a task found with list_tasks and writes 'done:' with "
            + "today's date; a repeating task opens its next occurrence, like the app does. Name it by 'id', or by "
            + "'path' and 'line' (1-based) with the required 'expected_text'. If the task is not where it was, the "
            + "call fails: list the tasks again.",
        inputSchema: objectSchema([
            "id": ["type": "string", "description": "The 'id' of the task from list_tasks."],
            "path": pathProperty,
            "line": ["type": "integer", "minimum": 1, "description": "1-based line of the task in the note."],
            "expected_text": ["type": "string", "description": "The text of the task, as list_tasks shows it."],
        ]),
        readOnly: false
    ) { arguments in
        try await writer.call(tool: "complete_task", arguments) {
            try arguments.requireOnly(["id", "path", "line", "expected_text"])
            let change = try TaskChange(ToolArguments(["state": "done"]), writer.configuration.notes)
            let target = try await taskTarget(arguments, writer)
            return try await writer.modify(tool: "complete_task", path: target.path) { current in
                try change.apply(to: current, target: target)
            }
        }
    }
}

private struct TaskTarget {
    var path: String
    /// 0-based.
    var line: Int
    var expectedText: String
    /// The due date the indexed task had (only when the task was found by its ID). A recurring task that was
    /// completed by an earlier call has the next occurrence on the same line with the same text; only the due date
    /// tells them apart, so a retry with the same ID is refused instead of completing the next occurrence.
    var expectedDue: TaskDue??
}

private struct TaskChange {
    var state: TaskState?
    var due: TaskDue??
    var priority: TaskPriority??
    var today: TaskDate

    init(_ arguments: ToolArguments, _ notes: NoteToolsConfiguration) throws {
        guard let today = TaskDate(notes.clock(), in: notes.timeZone) else {
            throw ToolError("The current date is out of range.")
        }
        self.today = today
        if let name = try arguments.string("state") {
            switch name {
            case "open": state = .open
            case "in-progress": state = .inProgress
            case "done": state = .done
            case "cancelled": state = .cancelled
            case "postponed": state = .postponed
            default:
                throw ToolError("'state' must be open, in-progress, done, cancelled or postponed.")
            }
        }
        if let text = try arguments.string("due") { due = .some(text == "none" ? nil : try parseDue(text)) }
        if let name = try arguments.string("priority") { priority = .some(try parsePriority(name)) }
        if state == nil && due == nil && priority == nil {
            throw ToolError("Nothing to change: give 'state', 'due' or 'priority'.")
        }
    }

    func apply(to current: String, target: TaskTarget) throws -> NoteChange {
        guard let item = TaskItem.parseAll(in: current).first(where: { $0.lineNumber == target.line }),
            item.text == target.expectedText
        else {
            throw WriteConflict(
                message: "The task is not at that line of the note any more. Nothing was changed: list the tasks again."
            )
        }
        if let expectedDue = target.expectedDue, item.due != expectedDue {
            throw WriteConflict(
                message: "The task has changed since it was listed (for example a repeating task was already completed"
                    + " and its next occurrence is here). Nothing was changed: list the tasks again.")
        }
        var text = current
        var parts: [String] = []
        var extra: [String: JSONValue] = [:]
        // A repeating task that is completed is not just ticked: the next occurrence appears (docs/07).
        let completes =
            state == .done && item.recurrence != nil
            && (item.state == .open || item.state == .inProgress || item.state == .postponed)
        if completes && (due != nil || priority != nil) {
            throw ToolError(
                "A repeating task cannot be completed and given a new 'due' or 'priority' in one call: the next"
                    + " occurrence gets its date from the series. Nothing was changed. Complete it first, then update"
                    + " the next occurrence.")
        }
        if let reopened = try reopen(item, in: current, target: target) { return reopened }
        let recurring = completes ? TaskItem.completeRecurring(in: current, line: target.line, today: today) : nil
        if let completion = recurring {
            text = completion.text
            let next = completion.nextDue.date.description + (completion.nextDue.time.map { " \($0)" } ?? "")
            parts.append("completed a repeating task, next due \(next)")
            extra["nextDue"] = .string(next)
            extra["nextLine"] = .int(completion.openLine + 1)
        } else if state != nil || due != nil || priority != nil {
            let state = state
            let due = due
            let priority = priority
            let today = today
            guard
                let edited = TaskItem.edit(
                    in: current, line: target.line,
                    { task in
                        if let state { task.setState(state, completedOn: state == .done ? today : nil) }
                        if let due { task.setDue(due) }
                        if let priority { task.setPriority(priority) }
                    })
            else { throw ToolError("The line is not a task.") }
            text = edited
            if let state { parts.append("state \(Self.name(item.state)) -> \(Self.name(state))") }
            if due != nil { parts.append("due date changed") }
            if priority != nil { parts.append("priority changed") }
        }
        return NoteChange(text: text, summary: "task: " + parts.joined(separator: ", "), extra: extra)
    }

    /// Reopening a done repeating task takes back its completion: the next occurrence it inserted goes away.
    private func reopen(_ item: TaskItem, in current: String, target: TaskTarget) throws -> NoteChange? {
        guard let state, state == .open || state == .inProgress, item.state == .done, item.recurrence != nil,
            let text = TaskItem.reopenRecurring(in: current, line: target.line, to: state, today: today)
        else { return nil }
        if due != nil || priority != nil {
            // The reopened task would no longer match its completed line, so it would lose its identity.
            throw ToolError(
                "A completed repeating task cannot be reopened and given a new 'due' or 'priority' in one call."
                    + " Nothing was changed. Reopen it first, then update it.")
        }
        let parts = ["state done -> \(Self.name(state)), the next occurrence was removed"]
        return NoteChange(text: text, summary: "task: " + parts.joined(separator: ", "), extra: [:])
    }

    static func name(_ state: TaskState) -> String {
        switch state {
        case .open: "open"
        case .inProgress: "in-progress"
        case .done: "done"
        case .cancelled: "cancelled"
        case .postponed: "postponed"
        }
    }
}
