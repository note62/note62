import Foundation
import IndexKit
import TasksKit
import VaultKit

// The tools for habits (#1052): a habit is a note with the frontmatter key `habit`, its record the list under
// `## !record` (docs/07). The goal, the record and the states are those of `TasksKit`, the habits are found through the
// index, and a day is written the way the task tools write (``NoteWriter``).
//
// They are offered by the server of the app and by `note62d`, not by the stdio server, so they are not part of
// ``readOnlyNoteTools(_:)`` and ``noteWriteTools(_:actor:)``, which every host uses.

private let unreadableGoalHint =
    "The goal cannot be read. It is one of: every day, every mon,wed,fri, every week, 3x week, 10x month."

/// `list_habits` and `get_habit`.
public func habitTools(_ configuration: NoteToolsConfiguration) -> [MCPTool] {
    let access = NoteAccess(configuration: configuration)
    return [listHabitsTool(configuration, access), getHabitTool(configuration, access)]
        .map { $0.needingJournals(access) }
}

/// `log_habit` and `unlog_habit`, under the rules of the write tools.
public func habitWriteTools(_ configuration: NoteWriteConfiguration, actor: WriteActor) -> [MCPTool] {
    let writer = NoteWriter(configuration, actor: actor)
    return [logHabitTool(writer), unlogHabitTool(writer)].map { $0.forPrograms(writer) }
}

// MARK: - Reading

private func listHabitsTool(_ configuration: NoteToolsConfiguration, _ access: NoteAccess) -> MCPTool {
    MCPTool(
        name: "list_habits", title: "Habits",
        description:
            "The habits of the vault: notes with a 'habit' goal. Each has its path, name, goal, 'state' today (done, "
            + "done-today, open, urgent, missed, unreadable-goal), 'progress' of the current period and "
            + "'checkedToday'. Habits of locked notes are not listed.",
        inputSchema: objectSchema([
            "limit": Paging.limitProperty(configuration), "cursor": Paging.cursorProperty,
        ]),
        outputSchema: OutputSchema.habits
    ) { arguments in
        try arguments.requireOnly(["limit", "cursor"])
        let paging = try Paging(arguments, configuration: configuration)
        let today = try currentDay(configuration)
        let paths = try await configuration.index.habitPaths().filter { access.canReveal($0) }
        let habits = paths.compactMap { path -> ListedHabit? in
            // The index can be behind the disk: what is no habit (any more) is left out.
            guard let text = habitText(path, configuration), let goal = HabitGoal.of(note: text) else { return nil }
            return ListedHabit(name: habitName(path), path: path, goal: goal, days: HabitRecord(note: text).days)
        }
        .sorted {
            let names = $0.name.localizedStandardCompare($1.name)
            return names == .orderedSame ? $0.path < $1.path : names == .orderedAscending
        }
        let (page, next) = paging.slice(habits)
        var items: [JSONValue] = []
        for habit in page {
            var item = summary(habit.path, habit.goal, habit.days, today)
            item["link"] = configuration.link(noteID: try await configuration.index.note(atPath: habit.path)?.stableID)
            items.append(.object(item))
        }
        return pageResult(
            items, next: next, extra: ["today": .string(today.description)], structuredOnly: ["link"])
    }
}

private struct ListedHabit {
    let name: String
    let path: String
    let goal: HabitGoal
    let days: Set<TaskDate>
}

/// The most days of the record one `get_habit` returns, the newest ones.
private let maxEntries = 500

private func getHabitTool(_ configuration: NoteToolsConfiguration, _ access: NoteAccess) -> MCPTool {
    MCPTool(
        name: "get_habit", title: "Get a habit",
        description:
            "One habit (see list_habits): its state, the checked days of the record from 'from' to 'to' (default: "
            + "the last 90 days) with their notes, and statistics over the whole record.",
        inputSchema: objectSchema(
            [
                "path": pathProperty,
                "from": ["type": "string", "description": "First day, 'YYYY-MM-DD'."],
                "to": ["type": "string", "description": "Last day, 'YYYY-MM-DD' (default: today)."],
            ], required: ["path"])
    ) { arguments in
        try arguments.requireOnly(["path", "from", "to"])
        let path = try access.notePath(try arguments.requiredString("path"))
        let today = try currentDay(configuration)
        let to = try day(arguments, "to") ?? today
        let from = try day(arguments, "from") ?? to.adding(days: -89) ?? to
        guard from <= to else { throw ToolError("'from' must not be after 'to'.") }
        if NoteAccess.isLocked(path) && !access.isHidden(path) { throw ToolError(lockedMessage) }
        guard access.canReveal(path) else {
            let lock = try? configuration.vault.url(for: path + Vault.lockedSuffix)
            if !access.isHidden(path), let lock, FileManager.default.fileExists(atPath: lock.path) {
                throw ToolError(lockedMessage)
            }
            throw ToolError("Note not found: \(path)")
        }
        guard let text = habitText(path, configuration) else { throw ToolError("Note not found: \(path)") }
        guard let goal = HabitGoal.of(note: text) else { throw notAHabit(path) }
        let record = HabitRecord(note: text)
        var seen: Set<TaskDate> = []
        let inRange = record.entries.filter { from...to ~= $0.date && seen.insert($0.date).inserted }
            .sorted { $0.date < $1.date }
        var result = summary(path, goal, record.days, today)
        result["from"] = .string(from.description)
        result["to"] = .string(to.description)
        result["entries"] = .array(
            inRange.suffix(maxEntries).map {
                var entry: [String: JSONValue] = ["date": .string($0.date.description)]
                if !$0.note.isEmpty { entry["note"] = .string(String($0.note.prefix(200))) }
                return .object(entry)
            })
        if inRange.count > maxEntries { result["truncated"] = true }
        if case .unreadable = goal {
        } else {
            let statistics = HabitStatistics(goal: goal, days: record.days, today: today)
            let unit =
                switch statistics.unit {
                case .days: "days"
                case .weeks: "weeks"
                case .months: "months"
                }
            result["statistics"] = [
                "unit": .string(unit), "inARow": .int(statistics.inARow), "met": .int(statistics.met),
                "finished": .int(statistics.finished), "total": .int(statistics.total),
            ]
        }
        return ToolOutput(.object(result))
    }
}

// MARK: - Writing

private func logHabitTool(_ writer: NoteWriter) -> MCPTool {
    MCPTool(
        name: "log_habit", title: "Check a habit",
        description:
            "Checks a day of a habit (today by default, or a past one) in the record of its note, with an optional "
            + "short 'note'. A day that is checked already stays as it is.",
        inputSchema: objectSchema(
            [
                "path": pathProperty,
                "date": ["type": "string", "description": "The day, 'YYYY-MM-DD' (default: today)."],
                "note": ["type": "string", "description": "What was done, on one line.", "maxLength": 200],
            ], required: ["path"]),
        readOnly: false
    ) { arguments in
        try await writer.call(tool: "log_habit", arguments) {
            try arguments.requireOnly(["path", "date", "note"])
            let comment = try arguments.string("note") ?? ""
            guard comment.count <= 200, !comment.contains(where: \.isNewline),
                !comment.unicodeScalars.contains(where: { $0.value < 0x20 && $0 != "\t" })
            else { throw ToolError("'note' must be one line of at most 200 characters.") }
            return try await setDay(writer, "log_habit", arguments, checked: true, comment: comment)
        }
    }
}

private func unlogHabitTool(_ writer: NoteWriter) -> MCPTool {
    MCPTool(
        name: "unlog_habit", title: "Uncheck a habit",
        description: "Removes a day (today by default) from the record of a habit.",
        inputSchema: objectSchema(
            [
                "path": pathProperty,
                "date": ["type": "string", "description": "The day, 'YYYY-MM-DD' (default: today)."],
            ], required: ["path"]),
        readOnly: false
    ) { arguments in
        try await writer.call(tool: "unlog_habit", arguments) {
            try arguments.requireOnly(["path", "date"])
            return try await setDay(writer, "unlog_habit", arguments, checked: false, comment: "")
        }
    }
}

private func setDay(
    _ writer: NoteWriter, _ tool: String, _ arguments: ToolArguments, checked: Bool, comment: String
) async throws -> WriteDone {
    let path = try writer.policy.notePath(try arguments.requiredString("path"))
    let today = try currentDay(writer.configuration.notes)
    let date = try day(arguments, "date") ?? today
    guard date <= today else { throw ToolError("A day to come cannot be changed. Nothing was changed.") }
    var done = try await writer.modify(tool: tool, path: path) { current in
        guard HabitGoal.of(note: current) != nil else { throw notAHabit(path) }
        // Nothing to do is nothing written, not even the stable ID a change would add.
        guard HabitRecord(note: current).days.contains(date) != checked else { return nil }
        let text =
            checked
            ? HabitRecord.checking(date, comment: comment, in: current) : HabitRecord.unchecking(date, in: current)
        guard let text else {
            throw ToolError(
                "The day could not be saved: the edit would change other days of the record. Nothing was changed; "
                    + "the owner of the note has to edit it.")
        }
        return NoteChange(text: text, summary: "habit: \(checked ? "checked" : "unchecked") \(date)")
    }
    if done.outcome == .unchanged {
        done.summary = "\(date) is \(checked ? "already checked" : "not checked"). Nothing was changed."
    }
    done.extra["date"] = .string(date.description)
    return done
}

// MARK: - Shared

func currentDay(_ configuration: NoteToolsConfiguration) throws -> TaskDate {
    guard let today = TaskDate(configuration.clock(), in: configuration.timeZone) else {
        throw ToolError("The current date is out of range.")
    }
    return today
}

private func day(_ arguments: ToolArguments, _ key: String) throws -> TaskDate? {
    guard let text = try arguments.string(key) else { return nil }
    guard let date = TaskDate(text) else { throw ToolError("'\(key)' must be a real day as 'YYYY-MM-DD'.") }
    return date
}

/// The text of a note that may be revealed, nil when it cannot be read as one.
private func habitText(_ path: String, _ configuration: NoteToolsConfiguration) -> String? {
    guard let text = try? configuration.vault.readNote(at: path, maxBytes: configuration.maxFileBytes),
        !WritePolicy.looksLocked(text)
    else { return nil }
    return text
}

private func notAHabit(_ path: String) -> ToolError {
    ToolError("The note is not a habit (it has no 'habit' in its frontmatter): \(path)")
}

private func habitName(_ path: String) -> String {
    let file = VaultPath.name(of: path)
    return NoteAccess.isNote(file) ? String(file.dropLast(3)) : file
}

private func goalText(_ goal: HabitGoal) -> String {
    switch goal {
    case .daily: "every day"
    case .weekdays(let days): "every " + days.map(\.rawValue).joined(separator: ",")
    case .perWeek(let count): "\(count)x week"
    case .perMonth(let count): "\(count)x month"
    case .unreadable(let text): text
    }
}

private func summary(
    _ path: String, _ goal: HabitGoal, _ days: Set<TaskDate>, _ today: TaskDate
) -> [String: JSONValue] {
    let status = HabitStatus(goal: goal, days: days, today: today)
    let state =
        switch status.state {
        case .done: "done"
        case .doneToday: "done-today"
        case .open: "open"
        case .urgent: "urgent"
        case .missed: "missed"
        case .unreadableGoal: "unreadable-goal"
        }
    var item: [String: JSONValue] = [
        "path": .string(path), "name": .string(habitName(path)), "goal": .string(goalText(goal)),
        "state": .string(state), "checkedToday": .bool(status.isCheckedToday),
        "plannedToday": .bool(status.isPlannedToday),
    ]
    if let progress = status.progress {
        item["progress"] = ["done": .int(progress.done), "target": .int(progress.target)]
    }
    if status.state == .unreadableGoal { item["hint"] = .string(unreadableGoalHint) }
    return item
}
