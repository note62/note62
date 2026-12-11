import Foundation
import IndexKit
import TasksKit
import VaultKit

/// The read-only tools of the Note62 MCP server (docs/08, docs/13). They change nothing in the vault.
///
/// | Tool | Does |
/// | --- | --- |
/// | `search_notes` | full text search over the index |
/// | `read_note` | the text of a note, whole or a range of lines or a section |
/// | `list_notes` | a folder, or notes filtered by tag or frontmatter |
/// | `get_backlinks` | notes that link to a note |
/// | `list_tasks` | the task views of docs/07, with filters |
/// | `list_tags` | the tags of the vault with counts |
public func readOnlyNoteTools(_ configuration: NoteToolsConfiguration) -> [MCPTool] {
    let access = NoteAccess(configuration: configuration)
    return [
        searchNotesTool(configuration, access),
        readNoteTool(configuration, access),
        listNotesTool(configuration, access),
        backlinksTool(configuration, access),
        listTasksTool(configuration, access),
        listTagsTool(configuration, access),
    ]
}

// MARK: - search_notes

private func searchNotesTool(_ configuration: NoteToolsConfiguration, _ access: NoteAccess) -> MCPTool {
    MCPTool(
        name: "search_notes", title: "Search notes",
        description:
            "Full text search over the titles and bodies of the notes. Case and diacritics do not matter "
            + "(\"ukol\" finds \"Úkol\"); all words must be in the note, \"quoted words\" are a phrase. "
            + "Returns path, title and a snippet with the match in **bold**. Locked notes are never searched.",
        inputSchema: objectSchema(
            [
                "query": ["type": "string", "description": "Words to look for.", "minLength": 1, "maxLength": 500],
                "folder": ["type": "string", "description": "Only notes in this folder (vault-relative) and below."],
                "mode": [
                    "type": "string", "enum": ["fulltext"],
                    "description": "Search mode. Only 'fulltext' exists so far (semantic search comes later).",
                ],
                "limit": Paging.limitProperty(configuration),
                "cursor": Paging.cursorProperty,
            ], required: ["query"])
    ) { arguments in
        try arguments.requireOnly(["query", "folder", "mode", "limit", "cursor"])
        let query = try arguments.requiredString("query").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty, query.count <= 500 else { throw ToolError("The query must have 1 to 500 characters.") }
        if let mode = try arguments.string("mode"), mode != "fulltext" {
            throw ToolError("Search mode '\(mode)' is not available. Only 'fulltext' is supported.")
        }
        let folder = try access.folder(try arguments.string("folder"))
        let paging = try Paging(arguments, configuration: configuration)
        if !folder.isEmpty && access.isHidden(folder, isDirectory: true) { return pageResult([], next: nil) }

        // Hidden notes are removed after the query, so read the ranked hits in batches until the page (and one
        // more hit, which tells whether a next page exists) is full or the hits are used up. There is no ceiling:
        // the cursor stays valid however deep the page lies.
        let batch = 200
        var skipped = 0
        var page: [SearchHit] = []
        var hasMore = false
        var position = 0
        scan: while true {
            try Task.checkCancellation()
            let hits = try await configuration.index.search(
                query, limit: batch, offset: position, folder: folder.isEmpty ? nil : folder)
            for hit in hits where access.canReveal(hit.note.path) {
                if skipped < paging.offset {
                    skipped += 1
                } else if page.count < paging.limit {
                    page.append(hit)
                } else {
                    hasMore = true
                    break scan
                }
            }
            if hits.count < batch { break }
            position += hits.count
        }
        let next = hasMore ? "o\(paging.offset + paging.limit)" : nil
        let items = page.map { hit -> JSONValue in
            [
                "path": .string(hit.note.path), "title": .string(hit.note.title),
                "snippet": .string(snippet(hit.snippet, limit: configuration.maxSnippetCharacters)),
                "modified": .string(hit.note.modified.isoString),
            ]
        }
        return pageResult(items, next: next)
    }
}

/// The snippet with the matches in `**bold**`, cut to `limit` characters.
private func snippet(_ snippet: Snippet, limit: Int) -> String {
    var result = ""
    var position = snippet.text.startIndex
    for range in snippet.highlights.sorted(by: { $0.lowerBound < $1.lowerBound }) where range.lowerBound >= position {
        result += snippet.text[position..<range.lowerBound] + "**" + snippet.text[range] + "**"
        position = range.upperBound
    }
    result += snippet.text[position...]
    return result.count > limit ? String(result.prefix(limit)) + "…" : result
}

// MARK: - get_backlinks

private func backlinksTool(_ configuration: NoteToolsConfiguration, _ access: NoteAccess) -> MCPTool {
    MCPTool(
        name: "get_backlinks", title: "Backlinks of a note",
        description:
            "Notes that link to the given note (wikilinks, Markdown links, embeds), with the line of the link. "
            + "Links written inside locked notes are not known.",
        inputSchema: objectSchema(
            [
                "path": ["type": "string", "description": "Vault-relative path of the note, e.g. 'Projects/Plan.md'."],
                "limit": Paging.limitProperty(configuration),
                "cursor": Paging.cursorProperty,
            ], required: ["path"])
    ) { arguments in
        try arguments.requireOnly(["path", "limit", "cursor"])
        let path = try access.notePath(try arguments.requiredString("path"))
        let paging = try Paging(arguments, configuration: configuration)
        if NoteAccess.isLocked(path) && !access.isHidden(path) { throw ToolError(lockedMessage) }
        guard !access.isHidden(path), let note = try await configuration.index.note(atPath: path),
            access.canReveal(note.path)
        else {
            throw ToolError("Note not found: \(path)")
        }
        let links = try await configuration.index.backlinks(to: note.id).filter { access.canReveal($0.source.path) }
        let (page, next) = paging.slice(links)
        let items = page.map { backlink -> JSONValue in
            var item: [String: JSONValue] = [
                "path": .string(backlink.source.path), "title": .string(backlink.source.title),
                "line": .int(backlink.link.line + 1), "kind": .string(backlink.link.kind.rawValue),
                "link": .string(backlink.link.target),
            ]
            if let heading = backlink.link.heading { item["heading"] = .string(heading) }
            return .object(item)
        }
        return pageResult(items, next: next, extra: ["path": .string(note.path)])
    }
}

let lockedMessage = "This note is locked. Its content is not available to agents."

// MARK: - list_tags

private func listTagsTool(_ configuration: NoteToolsConfiguration, _ access: NoteAccess) -> MCPTool {
    MCPTool(
        name: "list_tags", title: "Tags of the vault",
        description: "The tags used in the vault (frontmatter and inline) with the number of notes, sorted by name.",
        inputSchema: objectSchema([
            "prefix": ["type": "string", "description": "Only tags that start with this text (without '#')."],
            "limit": Paging.limitProperty(configuration),
            "cursor": Paging.cursorProperty,
        ])
    ) { arguments in
        try arguments.requireOnly(["prefix", "limit", "cursor"])
        let paging = try Paging(arguments, configuration: configuration)
        var prefix = try arguments.string("prefix") ?? ""
        if prefix.hasPrefix("#") { prefix.removeFirst() }
        prefix = prefix.precomposedStringWithCanonicalMapping.lowercased()
        var tags = try await configuration.index.tags().filter { $0.tag.hasPrefix(prefix) }
        var counts: [String: Int] = [:]
        if access.hasExclusions {
            // The counts of the index include the excluded folders; count again from the visible notes.
            for tag in tags {
                try Task.checkCancellation()
                let notes = try await configuration.index.notes(taggedWith: tag.tag, includeSubtags: false)
                counts[tag.tag] = notes.filter { access.canList($0.path) }.count
            }
            tags = tags.filter { counts[$0.tag, default: 0] > 0 }
        }
        let (page, next) = paging.slice(tags)
        let items = page.map { tag -> JSONValue in
            ["tag": .string(tag.name), "noteCount": .int(counts[tag.tag] ?? tag.noteCount)]
        }
        return pageResult(items, next: next)
    }
}

// MARK: - list_tasks

private func listTasksTool(_ configuration: NoteToolsConfiguration, _ access: NoteAccess) -> MCPTool {
    MCPTool(
        name: "list_tasks", title: "Tasks",
        description:
            "Tasks of the vault by view (docs/07): today, overdue, upcoming, in-progress, no-date, tag, done. "
            + "Tasks of locked notes are not included. Lines are 1-based.",
        inputSchema: objectSchema([
            "view": [
                "type": "string", "enum": ["today", "overdue", "upcoming", "in-progress", "no-date", "tag", "done"],
                "description": "The view (default 'today'). 'tag' needs the 'tag' argument.",
            ],
            "folder": ["type": "string", "description": "Only tasks of notes in this folder and below."],
            "tag": ["type": "string", "description": "Only tasks with this tag (without '#')."],
            "priority": ["type": "string", "enum": ["low", "medium", "high"], "description": "Only this priority."],
            "include": [
                "type": "array", "items": ["type": "string", "enum": ["done", "cancelled"]],
                "description": "Also show tasks in these states.",
            ],
            "today": [
                "type": "string", "description": "The day the views are relative to, 'YYYY-MM-DD' (default: today).",
            ],
            "limit": Paging.limitProperty(configuration),
            "cursor": Paging.cursorProperty,
        ])
    ) { arguments in
        try arguments.requireOnly(["view", "folder", "tag", "priority", "include", "today", "limit", "cursor"])
        let paging = try Paging(arguments, configuration: configuration)
        let view = try parseView(try arguments.string("view"))
        let folder = try access.folder(try arguments.string("folder"))
        var tag = try arguments.string("tag")
        if tag?.hasPrefix("#") == true { tag?.removeFirst() }
        if view == .tag && (tag ?? "").isEmpty { throw ToolError("The 'tag' view needs the 'tag' argument.") }
        var query = TaskQuery(view: view, folder: folder.isEmpty ? nil : folder, tag: tag)
        if let priority = try arguments.string("priority") {
            switch priority {
            case "low": query.priority = .low
            case "medium": query.priority = .medium
            case "high": query.priority = .high
            default: throw ToolError("Argument 'priority' must be low, medium or high.")
            }
        }
        for name in try arguments.stringArray("include") ?? [] {
            switch name {
            case "done": query.include.insert(.done)
            case "cancelled": query.include.insert(.cancelled)
            default: throw ToolError("Argument 'include' accepts only done and cancelled.")
            }
        }
        let context = try taskContext(arguments, configuration)
        let groups = try await configuration.index.tasks(query, context: context)
        var rows: [(IndexedTask, String)] = []
        for group in groups {
            for task in group.tasks where access.canReveal(task.notePath) {
                rows.append((task, groupLabel(group.kind)))
            }
        }
        let (page, next) = paging.slice(rows)
        return pageResult(
            page.map { taskJSON($0.0, group: $0.1) }, next: next, extra: ["today": .string(context.today.description)])
    }
}

private func parseView(_ name: String?) throws -> TaskView {
    guard let name else { return .today }
    guard let view = TaskView(rawValue: name) else {
        throw ToolError("Unknown view '\(name)'. Use: \(TaskView.allCases.map(\.rawValue).joined(separator: ", ")).")
    }
    return view
}

private func taskContext(_ arguments: ToolArguments, _ config: NoteToolsConfiguration) throws -> TaskViewContext {
    if let text = try arguments.string("today") {
        guard let date = TaskDate(text) else { throw ToolError("Argument 'today' must be a date 'YYYY-MM-DD'.") }
        return TaskViewContext(today: date)
    }
    guard let context = TaskViewContext(now: config.clock(), timeZone: config.timeZone) else {
        throw ToolError("The current date is out of range.")
    }
    return context
}

private func groupLabel(_ kind: TaskGroupKind) -> String {
    switch kind {
    case .overdue: "overdue"
    case .today: "today"
    case .day(let date): date.description
    case .all: "all"
    }
}

private func taskJSON(_ indexed: IndexedTask, group: String) -> JSONValue {
    let task = indexed.task
    let state: String
    switch task.state {
    case .open: state = "open"
    case .inProgress: state = "in-progress"
    case .done: state = "done"
    case .cancelled: state = "cancelled"
    }
    var item: [String: JSONValue] = [
        "id": .string(indexed.id), "path": .string(indexed.notePath), "line": .int(indexed.line + 1),
        "state": .string(state), "text": .string(task.text), "group": .string(group),
        "tags": .array(task.tags.map { .string($0) }),
    ]
    if let due = task.due {
        item["due"] = .string(due.date.description + (due.time.map { " \($0)" } ?? ""))
    }
    if let priority = task.priority { item["priority"] = .string(["low", "medium", "high"][priority.rawValue - 1]) }
    if let done = task.completedOn { item["done"] = .string(done.description) }
    if indexed.subtaskCount > 0 {
        item["subtasks"] = ["total": .int(indexed.subtaskCount), "done": .int(indexed.completedSubtaskCount)]
    }
    return .object(item)
}
