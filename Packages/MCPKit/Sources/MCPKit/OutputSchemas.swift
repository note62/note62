import Foundation
import VaultKit

/// The structured results of the tools programs rely on (docs/08, "Interface for programs"). A program reads
/// `structuredContent`; the text stays as it is for agents. Results may get new fields, so the schemas do not forbid
/// unknown ones. Changing what is here can break a client: see ``MCPServerInfo/interfaceVersion``.
enum OutputSchema {
    static let search = page(
        [
            "path": path, "title": title,
            "snippet": text("The part of the text that matched, with the words found in **bold**."),
            "modified": time, "line": line, "attachment": text("The image or PDF whose text matched."), "link": link,
        ], required: ["path", "title", "snippet", "modified"])

    static let note = object(
        [
            "path": path, "title": title, "version": text("Changes with the text of the note."),
            "totalLines": integer, "startLine": integer, "endLine": integer, "text": text("The Markdown text."),
            "truncated": boolean, "startCharacter": integer, "nextStartLine": integer, "nextStartCharacter": integer,
            "lastLineCut": boolean, "heading": text("The heading of the section that was asked for."), "link": link,
        ], required: ["path", "title", "version", "totalLines", "startLine", "endLine", "text", "truncated"])

    static let tasks = page(
        [
            "id": text("Names the task for update_task and complete_task."), "path": path, "noteTitle": title,
            "line": line, "text": text("The task without its dates, tags and marks."),
            "state": oneOf(["open", "in-progress", "done", "cancelled", "postponed"]),
            "group": text("overdue, today, a day 'YYYY-MM-DD' (view upcoming) or all."),
            "tags": ["type": "array", "items": ["type": "string"]],
            "due": text("'YYYY-MM-DD' or 'YYYY-MM-DD HH:MM'."), "priority": oneOf(["low", "medium", "high"]),
            "done": day, "subtasks": object(["total": integer, "done": integer], required: ["total", "done"]),
            "link": link,
        ], required: ["id", "path", "line", "state", "text", "group", "tags"], extra: ["today": day])

    static let taskCounts = object(
        ["today": day, "dueToday": integer, "overdue": integer, "doneToday": integer],
        required: ["today", "dueToday", "overdue", "doneToday"])

    static let habits = page(
        [
            "path": path, "name": name, "goal": text("For example 'every day' or '3x week'."),
            "state": oneOf(["done", "done-today", "open", "urgent", "missed", "unreadable-goal"]),
            "checkedToday": boolean, "plannedToday": boolean,
            "progress": object(["done": integer, "target": integer], required: ["done", "target"]),
            "hint": text("What is wrong with a goal that cannot be read."), "link": link,
        ], required: ["path", "name", "goal", "state", "checkedToday", "plannedToday"], extra: ["today": day])

    static let recentNotes = page(
        ["path": path, "title": title, "name": name, "modified": time, "link": link],
        required: ["path", "title", "name", "modified"], isPaged: false)

    static let favorites = page(
        [
            "path": path, "title": title, "name": name, "kind": oneOf(["note", "file"]), "modified": time, "link": link,
        ], required: ["path", "title", "name", "kind"])

    static let journals = page(
        [
            "id": text("Names the journal."), "name": text("The name of the folder of the journal."),
            "state": oneOf(["open", "closed", "locked"]), "path": text("The folder; only of an open journal."),
        ], required: ["id", "name", "state"])

    // MARK: - Writing

    /// By the name of the tool.
    static let writes: [String: JSONValue] = [
        "create_note": written(), "add_task": written(), "capture": written(),
        "update_task": writtenTask, "complete_task": writtenTask,
        "log_habit": written(["date": day]), "unlog_habit": written(["date": day]),
        "add_journal_entry": written(
            [
                "journal": text("The name of the journal."), "state": oneOf(["open", "closed", "locked"]), "date": day,
                "path": text("The entry; only in an open journal."),
            ], required: ["journal", "state", "date", "outcome", "summary"]),
        "get_daily_note": dailyNote,
    ]

    /// The daily note: of the tool that only reads, the first two and the link.
    static let dailyNote = object(
        written([
            "exists": boolean, "created": boolean, "content": text("The Markdown text."), "truncated": boolean,
            "startCharacter": integer, "nextStartCharacter": integer,
        ])["properties"]?.objectValue ?? [:], required: ["path", "exists"])

    private static let writtenTask = written([
        "nextDue": text("When the next one of a repeating task is due, as in list_tasks."), "nextLine": line,
    ])

    private static func written(
        _ extra: [String: JSONValue] = [:], required: [String] = ["path", "outcome", "summary"]
    ) -> JSONValue {
        let common: [String: JSONValue] = [
            "path": path, "summary": text("What was done, for a person."),
            "outcome": oneOf(["applied", "proposed", "unchanged"]), "bytes": integer,
            "version": text("The version that was replaced; of get_daily_note the one of the text."),
            "proposal": text("The note with the proposal, when the caller may only propose."),
            "note": text("An explanation for a person."), "link": link,
        ]
        return object(common.merging(extra) { _, new in new }, required: required)
    }

    // MARK: - Parts

    static let path = text("The path in the vault.")
    static let title = text("The title of the note: from its frontmatter, else its first heading, else its name.")
    static let name = text("The name of the file without '.md'.")
    static let link = text("Opens the note in Note62. Missing when the note has no 'id'.")
    static let day = text("'YYYY-MM-DD'.")
    static let time = text("The time of the last change, ISO 8601 in UTC.")
    static let line: JSONValue = ["type": "integer", "description": "1-based."]
    static let integer: JSONValue = ["type": "integer"]
    static let boolean: JSONValue = ["type": "boolean"]

    static func text(_ description: String) -> JSONValue {
        ["type": "string", "description": .string(description)]
    }

    static func oneOf(_ values: [String]) -> JSONValue {
        ["type": "string", "enum": .array(values.map { .string($0) })]
    }

    static func object(_ properties: [String: JSONValue], required: [String]) -> JSONValue {
        [
            "type": "object", "properties": .object(properties),
            "required": .array(required.map { .string($0) }),
        ]
    }

    private static func page(
        _ item: [String: JSONValue], required: [String], extra: [String: JSONValue] = [:], isPaged: Bool = true
    ) -> JSONValue {
        var properties = extra
        properties["items"] = ["type": "array", "items": object(item, required: required)]
        if isPaged { properties["nextCursor"] = text("Give it as 'cursor' to get the next page.") }
        return object(properties, required: ["items"] + extra.keys.sorted())
    }
}

extension NoteToolsConfiguration {
    /// The link that opens the note with the stable ID `noteID` in the app (docs/10).
    func link(noteID: String?) -> JSONValue? {
        guard linksNotes, let noteID, let link = NoteLink(vaultID: vault.id, noteID: noteID) else { return nil }
        return .string(link.urlString)
    }
}
