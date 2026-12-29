import Foundation
import IndexKit
import TasksKit
import VaultKit

/// The read-only tools of the Note62 MCP server (docs/08, docs/13). They change nothing in the vault.
///
/// | Tool | Does |
/// | --- | --- |
/// | `search_notes` | full text search over the index, or the meaning of the notes (`semantic`) |
/// | `read_note` | the text of a note, whole or a range of lines or a section |
/// | `list_notes` | a folder, or notes filtered by tag or frontmatter |
/// | `get_backlinks` | notes that link to a note |
/// | `list_tasks` | the task views of docs/07, with filters |
/// | `list_tags` | the tags of the vault with counts |
/// | `get_outline` | the headings of a note |
/// | `list_recent_notes`, `list_favorites`, `count_tasks`, `list_journals` | `OverviewTools.swift` |
/// | `get_daily_note` | the daily note without `create` (`NoteDailyTools.swift`) |
public func readOnlyNoteTools(_ configuration: NoteToolsConfiguration) -> [MCPTool] {
    let access = NoteAccess(configuration: configuration)
    return [
        searchNotesTool(configuration, access),
        readNoteTool(configuration, access),
        listNotesTool(configuration, access),
        backlinksTool(configuration, access),
        listTasksTool(configuration, access),
        listTagsTool(configuration, access),
        outlineNoteTool(configuration, access),
        recentNotesTool(configuration, access),
        favoritesTool(configuration, access),
        countTasksTool(configuration, access),
        listJournalsTool(configuration, access),
        readDailyNoteTool(configuration, access),
    ].map { $0.needingJournals(access) }
}

// MARK: - search_notes

/// How many ranked notes the semantic mode looks at, however deep the page: fixed, because the order of a fused
/// ranking changes with the depth, and pages of different depths would not continue each other.
private let semanticSearchDepth = 1_000

private let modeDescription =
    "'fulltext' (default) needs the words in the note; 'semantic' ranks by meaning as well. "
    + "Semantic search is not available on every host: the call fails with a message when it is not."

private func searchNotesTool(_ configuration: NoteToolsConfiguration, _ access: NoteAccess) -> MCPTool {
    MCPTool(
        name: "search_notes", title: "Search notes",
        description:
            "Search the notes. Mode 'fulltext' (the default): full text over the titles and bodies; case and "
            + "diacritics do not matter (\"ukol\" finds \"Úkol\"), all words must be in the note, \"quoted "
            + "words\" are a phrase. Mode 'semantic': finds notes by meaning, so the words of the query need not "
            + "be in the note (\"co jsem psal o opravě kola\" finds a note about a bicycle service); it also "
            + "uses the full text and the text recognized in images and PDFs the notes use, and works with the "
            + "notes that are indexed so far. Returns path, title and a snippet (with the match in **bold** "
            + "where the words matched); for a semantic match also the 1-based line the part starts on, and the "
            + "attachment when the text of an image or PDF matched. Locked notes are never searched. "
            + "Semantic mode lists the best 1000 notes at most.",
        inputSchema: objectSchema(
            [
                "query": ["type": "string", "description": "Words to look for.", "minLength": 1, "maxLength": 500],
                "folder": ["type": "string", "description": "Only notes in this folder (vault-relative) and below."],
                "mode": [
                    "type": "string", "enum": ["fulltext", "semantic"],
                    "description": .string(modeDescription),
                ],
                "limit": Paging.limitProperty(configuration),
                "cursor": Paging.cursorProperty,
            ], required: ["query"]),
        outputSchema: OutputSchema.search
    ) { arguments in
        try arguments.requireOnly(["query", "folder", "mode", "limit", "cursor"])
        let query = try arguments.requiredString("query").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty, query.count <= 500 else { throw ToolError("The query must have 1 to 500 characters.") }
        let semantic: Bool
        switch try arguments.string("mode") {
        case nil, "fulltext": semantic = false
        case "semantic": semantic = true
        case let mode?:
            throw ToolError("Search mode '\(mode)' is not available. Use 'fulltext' or 'semantic'.")
        }
        if semantic && configuration.embedder == nil {
            throw ToolError(
                "Semantic search is not available on this server: it has no embedding model. Use mode 'fulltext'.")
        }
        let folder = try access.folder(try arguments.string("folder"))
        let paging = try Paging(arguments, configuration: configuration)
        if !folder.isEmpty && access.isHidden(folder, isDirectory: true) { return pageResult([], next: nil) }

        let found = try await rankedNotes(
            query, semantic: semantic, folder: folder, paging: paging, configuration: configuration)
        let hasMore = found.count > paging.offset + paging.limit
        let page = Array(found.dropFirst(paging.offset).prefix(paging.limit))
        let next = hasMore ? "o\(paging.offset + paging.limit)" : nil
        let items = page.map { hit -> JSONValue in
            var item: [String: JSONValue] = [
                "path": .string(hit.note.path), "title": .string(hit.note.title),
                "snippet": .string(snippet(hit.snippet, limit: configuration.maxSnippetCharacters)),
                "modified": .string(hit.note.modified.isoString),
            ]
            if let line = hit.line { item["line"] = .int(line + 1) }
            if let attachment = hit.attachment { item["attachment"] = .string(attachment) }
            item["link"] = configuration.link(noteID: hit.note.stableID)
            return .object(item)
        }
        return pageResult(items, next: next, structuredOnly: ["link"])
    }
}

/// The notes a search finds that the agent may see, best first: read in growing batches until the page (and one more
/// hit, which tells whether a next page exists) is full or the hits are used up.
private func rankedNotes(
    _ query: String, semantic: Bool, folder: String, paging: Paging, configuration: NoteToolsConfiguration
) async throws -> [FoundNote] {
    let access = NoteAccess(configuration: configuration)
    // The full text search removes hidden notes after the query, so read its ranked hits in growing batches until
    // the page (and one more hit, which tells whether a next page exists) is full or the hits are used up. There
    // is no ceiling: the cursor stays valid however deep the page lies. The semantic ranking has a fixed depth
    // instead: its order depends on how many hits are asked for, so a page deeper than that would not continue
    // the previous one. Its lists skip hidden notes while they are read (`allowNote`), so hidden notes do not use
    // up that depth.
    var found: [FoundNote] = []
    var depth = semantic ? semanticSearchDepth : 200
    // Text of an attachment in a folder hidden from agents is hidden too, and must not lift the note either.
    let searchesAttachments = configuration.searchesAttachmentText
    let allowAttachment: @Sendable (String) -> Bool = { searchesAttachments && !access.isHidden($0) }
    // Hidden notes do not even take a place in the ranking; `canReveal` (the disk) is the last check.
    let allowNote: @Sendable (String) -> Bool = { !access.isHidden($0) }
    while true {
        try Task.checkCancellation()
        let hits: [FoundNote]
        if semantic {
            hits = try await configuration.index.hybridSearch(
                query, embedder: configuration.embedder, mode: .hybrid, limit: depth,
                folder: folder.isEmpty ? nil : folder, allowNote: allowNote, allowAttachment: allowAttachment
            ).map(FoundNote.init)
        } else {
            hits = try await configuration.index.search(
                query, limit: depth, folder: folder.isEmpty ? nil : folder
            ).map(FoundNote.init)
        }
        // The page and one more hit are all that is needed: the disk is looked at no further than that.
        found = []
        for hit in hits where access.canReveal(hit.note.path) {
            found.append(hit)
            if found.count > paging.offset + paging.limit { break }
        }
        if semantic || found.count > paging.offset + paging.limit || hits.count < depth { break }
        depth *= 4
    }
    return found
}

/// A hit of either search, as the tool lists it.
private struct FoundNote {
    var note: IndexedNote
    var snippet: Snippet
    var line: Int?
    var attachment: String?

    init(_ hit: SearchHit) {
        note = hit.note
        snippet = hit.snippet
    }

    init(_ hit: RankedHit) {
        note = hit.note
        snippet = hit.snippet
        line = hit.line
        attachment = hit.attachment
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
        let locked = access.hasLockedNotes()
        if access.hasExclusions || locked {
            // The counts of the index include what an agent does not see; count again from the visible notes.
            for tag in tags {
                try Task.checkCancellation()
                let notes = try await configuration.index.notes(taggedWith: tag.tag, includeSubtags: false)
                counts[tag.tag] =
                    notes.filter { access.canList($0.path) && !(locked && access.hasLockedTwin($0.path)) }.count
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
            "Tasks of the vault by view (docs/07): today, overdue, upcoming, in-progress, postponed, no-date, tag, done. "
            + "Tasks of locked notes and of the archive are not included (name a folder in the archive to get them). "
            + "Lines are 1-based.",
        inputSchema: objectSchema([
            "view": [
                "type": "string",
                "enum": ["today", "overdue", "upcoming", "in-progress", "postponed", "no-date", "tag", "done"],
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
        ]),
        outputSchema: OutputSchema.tasks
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
        var titles: [String: String] = [:]
        for path in Set(page.map(\.0.notePath)) {
            titles[path] = try await configuration.index.note(atPath: path)?.title
        }
        let items = page.map { task, group -> JSONValue in
            var item = taskJSON(task, group: group)
            item["noteTitle"] = titles[task.notePath].map { .string($0) }
            item["link"] = configuration.link(noteID: task.noteStableID)
            return .object(item)
        }
        return pageResult(
            items, next: next, extra: ["today": .string(context.today.description)],
            structuredOnly: ["link", "noteTitle"])
    }
}

private func parseView(_ name: String?) throws -> TaskView {
    guard let name else { return .today }
    guard let view = TaskView(rawValue: name) else {
        throw ToolError("Unknown view '\(name)'. Use: \(TaskView.allCases.map(\.rawValue).joined(separator: ", ")).")
    }
    return view
}

func taskContext(_ arguments: ToolArguments, _ config: NoteToolsConfiguration) throws -> TaskViewContext {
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
    case .priority(let priority): "priority-\(priority.token.count)"
    }
}

private func taskJSON(_ indexed: IndexedTask, group: String) -> [String: JSONValue] {
    let task = indexed.task
    let state: String
    switch task.state {
    case .open: state = "open"
    case .inProgress: state = "in-progress"
    case .done: state = "done"
    case .cancelled: state = "cancelled"
    case .postponed: state = "postponed"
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
    return item
}
