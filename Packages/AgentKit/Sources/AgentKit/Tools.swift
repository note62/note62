import Foundation
import IndexKit
import TasksKit
import VaultKit

/// What a tool returns to the loop.
public struct ToolOutput: Sendable {
    /// The text the model gets as the tool result.
    public var text: String
    /// Set by the tools that suggest a change (`propose_edit`, `create_note`).
    public var proposal: EditProposal?
    /// The notes whose text (or a snippet of it) is in `text`: the conversation remembers them (docs/16).
    public var notePaths: [String]

    public init(_ text: String, proposal: EditProposal? = nil, notePaths: [String] = []) {
        self.text = text
        self.proposal = proposal
        self.notePaths = notePaths
    }
}

/// A tool of the agent loop: the spec the model sees and the code that runs it.
public struct AgentTool: Sendable {
    public let spec: ToolSpec
    public let run: @Sendable (JSONValue) async throws -> ToolOutput

    public init(spec: ToolSpec, run: @escaping @Sendable (JSONValue) async throws -> ToolOutput) {
        self.spec = spec
        self.run = run
    }
}

/// What the note tools work on and the limits they keep.
public struct VaultToolsConfiguration: Sendable {
    public var access: AgentNoteAccess
    public var index: VaultIndex
    public var proposals: ProposalStore
    /// `search_notes` and `list_tasks` return at most this many items.
    public var maxResults = 30
    /// `read_note` returns at most this many characters (the default, and the largest value the model may ask for).
    public var defaultNoteCharacters = 20_000
    public var maxNoteCharacters = 100_000
    /// Files above this size are not read.
    public var maxFileBytes = 4 * 1_048_576
    /// A proposal may write at most this many characters into a note.
    public var maxProposalCharacters = 500_000
    public var maxSnippetCharacters = 300
    /// The current time, for the "today" of the task views.
    public var clock: @Sendable () -> Date = { Date() }
    public var timeZone: TimeZone = .current

    public init(vault: Vault, index: VaultIndex, proposals: ProposalStore, excludedFolders: [String] = []) {
        access = AgentNoteAccess(vault: vault, excludedFolders: excludedFolders)
        self.index = index
        self.proposals = proposals
    }
}

/// The five tools of docs/08: three read, two only suggest.
///
/// | Tool | Does |
/// | --- | --- |
/// | `read_note` | the text of a note, a range of lines |
/// | `search_notes` | full text search over the index |
/// | `list_tasks` | task views of docs/07 |
/// | `propose_edit` | suggests replacing a passage of a note (a diff to approve, nothing is written) |
/// | `create_note` | suggests a new note (a diff to approve, nothing is written) |
public func vaultTools(_ configuration: VaultToolsConfiguration) -> [AgentTool] {
    [
        readNoteTool(configuration), searchNotesTool(configuration), listTasksTool(configuration),
        proposeEditTool(configuration), createNoteTool(configuration),
    ].map { tool in
        AgentTool(spec: tool.spec) { input in
            try configuration.access.requireReadableJournals()
            return try await tool.run(input)
        }
    }
}

// MARK: - Arguments

struct ToolArguments {
    let object: [String: JSONValue]

    init(_ value: JSONValue, allowed: Set<String>) throws {
        guard let object = value.objectValue else { throw ToolError("The arguments must be a JSON object.") }
        if let unknown = object.keys.sorted().first(where: { !allowed.contains($0) }) {
            throw ToolError("Unknown argument '\(unknown)'.")
        }
        self.object = object
    }

    func string(_ name: String) throws -> String? {
        guard let value = object[name], value != .null else { return nil }
        guard let text = value.stringValue else { throw ToolError("Argument '\(name)' must be a string.") }
        return text
    }

    func requiredString(_ name: String) throws -> String {
        guard let text = try string(name) else { throw ToolError("Argument '\(name)' is required.") }
        return text
    }

    func int(_ name: String, in range: ClosedRange<Int>) throws -> Int? {
        guard let value = object[name], value != .null else { return nil }
        guard let number = value.intValue, range.contains(number) else {
            throw ToolError("Argument '\(name)' must be an integer from \(range.lowerBound) to \(range.upperBound).")
        }
        return number
    }
}

private func schema(_ properties: [String: JSONValue], required: [String] = []) -> JSONValue {
    var object: [String: JSONValue] = ["type": "object", "properties": .object(properties)]
    if !required.isEmpty { object["required"] = .array(required.map { .string($0) }) }
    return .object(object)
}

// MARK: - read_note

private func readNoteTool(_ config: VaultToolsConfiguration) -> AgentTool {
    AgentTool(
        spec: ToolSpec(
            name: "read_note",
            description:
                "The Markdown text of a note, whole or a range of lines. Long notes are cut at 'max_characters'; "
                + "the result then says where to continue ('nextStartLine', and 'nextStartCharacter' when a single "
                + "long line was cut). Lines are 1-based. "
                + "A locked note cannot be read.",
            inputSchema: schema(
                [
                    "path": ["type": "string", "description": "Vault-relative path, e.g. 'Projects/Plan.md'."],
                    "start_line": ["type": "integer", "minimum": 1],
                    "end_line": ["type": "integer", "minimum": 1],
                    "start_character": [
                        "type": "integer", "minimum": 0,
                        "description": "Characters to skip in the first line (continues a line that was cut).",
                    ],
                    "max_characters": ["type": "integer", "minimum": 1, "maximum": .int(config.maxNoteCharacters)],
                ], required: ["path"]))
    ) { input in
        let arguments = try ToolArguments(
            input, allowed: ["path", "start_line", "end_line", "start_character", "max_characters"])
        let path = try config.access.normalizedPath(try arguments.requiredString("path"))
        let start = try arguments.int("start_line", in: 1...Int.max) ?? 1
        let end = try arguments.int("end_line", in: 1...Int.max)
        let budget =
            try arguments.int("max_characters", in: 1...config.maxNoteCharacters) ?? config.defaultNoteCharacters
        let offset = try arguments.int("start_character", in: 0...Int.max) ?? 0
        if let end, end < start { throw ToolError("'end_line' must not be before 'start_line'.") }

        let text = NoteText.normalized(try config.access.readText(path, maxBytes: config.maxFileBytes))
        try Task.checkCancellation()
        var lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        if lines.last?.isEmpty == true { lines.removeLast() }
        if !lines.isEmpty && start > lines.count {
            throw ToolError("'start_line' is beyond the end of the note (\(lines.count) lines).")
        }
        let last = min(end ?? lines.count, lines.count)
        var taken = start - 1
        var used = 0
        var chunk: [Substring] = []
        // A line longer than the budget is returned in pieces: `nextStartCharacter` says where the next piece starts.
        var nextOffset: Int?
        let skip = offset
        if skip > 0 {
            guard taken < lines.count, skip < max(lines[taken].count, 1) else {
                throw ToolError("'start_character' is beyond the end of the line.")
            }
        }
        while taken < last {
            var line = lines[taken]
            let isFirst = chunk.isEmpty && used == 0
            if isFirst && skip > 0 { line = line.dropFirst(skip) }
            if used + line.count + 1 > budget {
                if isFirst {
                    chunk.append(line.prefix(budget))
                    if line.count > budget {
                        nextOffset = (skip > 0 ? skip : 0) + budget
                    } else {
                        taken += 1
                    }
                }
                break
            }
            chunk.append(line)
            used += line.count + 1
            taken += 1
        }
        let more = nextOffset != nil || taken < last
        var result: [String: JSONValue] = [
            "path": .string(path), "totalLines": .int(lines.count), "startLine": .int(start),
            "endLine": .int(max(taken, start)), "truncated": .bool(more),
            "text": .string(chunk.joined(separator: "\n")),
        ]
        if let nextOffset {
            result["nextStartLine"] = .int(taken + 1)
            result["nextStartCharacter"] = .int(nextOffset)
        } else if taken < last {
            result["nextStartLine"] = .int(taken + 1)
        }
        return ToolOutput(JSONValue.object(result).text, notePaths: [path])
    }
}

// MARK: - search_notes

private func searchNotesTool(_ config: VaultToolsConfiguration) -> AgentTool {
    AgentTool(
        spec: ToolSpec(
            name: "search_notes",
            description:
                "Full text search over the titles and bodies of the notes. Case and diacritics do not matter; "
                + "all words must be in the note, \"quoted words\" are a phrase. Returns path, title and a snippet "
                + "with the match in **bold**. Locked notes are never searched.",
            inputSchema: schema(
                [
                    "query": ["type": "string", "minLength": 1, "maxLength": 500],
                    "folder": [
                        "type": "string", "description": "Only notes in this folder (vault-relative) and below.",
                    ],
                    "limit": ["type": "integer", "minimum": 1, "maximum": .int(config.maxResults)],
                ], required: ["query"]))
    ) { input in
        let arguments = try ToolArguments(input, allowed: ["query", "folder", "limit"])
        let query = try arguments.requiredString("query").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty, query.count <= 500 else { throw ToolError("The query must have 1 to 500 characters.") }
        let folder = try config.access.normalizedPath(try arguments.string("folder") ?? "")
        let limit = try arguments.int("limit", in: 1...config.maxResults) ?? min(10, config.maxResults)
        if !folder.isEmpty && config.access.isHidden(folder, isDirectory: true) {
            return ToolOutput(JSONValue.object(["results": []]).text)
        }
        // Hidden notes are removed after the query, so read the ranked hits page by page until enough visible ones
        // are collected or the hits run out (a large excluded folder must not hide the visible notes behind it).
        let pageSize = max(limit * 2, 50)
        let maxPages = 100
        var visible: [SearchHit] = []
        var offset = 0
        var seen: Set<String> = []
        for _ in 0..<maxPages {
            try Task.checkCancellation()
            let hits = try await config.index.search(
                query, limit: pageSize, offset: offset, folder: folder.isEmpty ? nil : folder)
            // A note that moved to a later page while the index changed is listed once.
            let fresh = firstOccurrences(hits, of: { $0.note.path }, seen: &seen)
            visible += fresh.filter { config.access.canUseNow($0.note.path) }
            if visible.count >= limit || hits.count < pageSize { break }
            offset += pageSize
        }
        let results = visible.prefix(limit).map { hit -> JSONValue in
            [
                "path": .string(hit.note.path), "title": .string(hit.note.title),
                "snippet": .string(snippetText(hit.snippet, limit: config.maxSnippetCharacters)),
                "modified": .string(hit.note.modified.ISO8601Format()),
            ]
        }
        return ToolOutput(
            JSONValue.object(["results": .array(Array(results))]).text,
            notePaths: visible.prefix(limit).map(\.note.path))
    }
}

/// The items whose key was not seen yet (and not twice in `items`), in order; the keys are added to `seen`.
func firstOccurrences<Item>(_ items: [Item], of key: (Item) -> String, seen: inout Set<String>) -> [Item] {
    items.filter { seen.insert(key($0)).inserted }
}

private func snippetText(_ snippet: Snippet, limit: Int) -> String {
    var result = ""
    var position = snippet.text.startIndex
    for range in snippet.highlights.sorted(by: { $0.lowerBound < $1.lowerBound }) where range.lowerBound >= position {
        result += snippet.text[position..<range.lowerBound] + "**" + snippet.text[range] + "**"
        position = range.upperBound
    }
    result += snippet.text[position...]
    return result.count > limit ? String(result.prefix(limit)) + "…" : result
}

// MARK: - list_tasks

private func listTasksTool(_ config: VaultToolsConfiguration) -> AgentTool {
    let views = TaskView.allCases.map { JSONValue.string($0.rawValue) }
    return AgentTool(
        spec: ToolSpec(
            name: "list_tasks",
            description:
                "Tasks of the vault by view: today, overdue, upcoming, in-progress, postponed, no-date, tag, done. "
                + "Tasks of locked notes and of the archive are not included (name a folder in the archive to get them). "
                + "Lines are 1-based.",
            inputSchema: schema([
                "view": ["type": "string", "enum": .array(views), "description": "The view (default 'today')."],
                "folder": ["type": "string", "description": "Only tasks of notes in this folder and below."],
                "tag": [
                    "type": "string", "description": "Only tasks with this tag, without '#'. The view 'tag' needs it.",
                ],
                "limit": ["type": "integer", "minimum": 1, "maximum": .int(config.maxResults)],
            ]))
    ) { input in
        let arguments = try ToolArguments(input, allowed: ["view", "folder", "tag", "limit"])
        var view = TaskView.today
        if let name = try arguments.string("view") {
            guard let parsed = TaskView(rawValue: name) else {
                throw ToolError(
                    "Unknown view '\(name)'. Use: \(TaskView.allCases.map(\.rawValue).joined(separator: ", ")).")
            }
            view = parsed
        }
        let folder = try config.access.normalizedPath(try arguments.string("folder") ?? "")
        var tag = try arguments.string("tag")
        if tag?.hasPrefix("#") == true { tag?.removeFirst() }
        if view == .tag && (tag ?? "").isEmpty { throw ToolError("The 'tag' view needs the 'tag' argument.") }
        let limit = try arguments.int("limit", in: 1...config.maxResults) ?? min(20, config.maxResults)
        guard let context = TaskViewContext(now: config.clock(), timeZone: config.timeZone) else {
            throw ToolError("The current date is out of range.")
        }
        let query = TaskQuery(view: view, folder: folder.isEmpty ? nil : folder, tag: tag)
        let groups = try await config.index.tasks(query, context: context)
        var items: [JSONValue] = []
        var itemPaths: [String] = []
        for group in groups {
            for task in group.tasks where config.access.canUseNow(task.notePath) {
                items.append(taskJSON(task, group: group.kind))
                itemPaths.append(task.notePath)
            }
        }
        let result: [String: JSONValue] = [
            "today": .string(context.today.description), "total": .int(items.count),
            "tasks": .array(Array(items.prefix(limit))),
        ]
        return ToolOutput(JSONValue.object(result).text, notePaths: Array(Set(itemPaths.prefix(limit))).sorted())
    }
}

private func taskJSON(_ indexed: IndexedTask, group: TaskGroupKind) -> JSONValue {
    let task = indexed.task
    let state: String
    switch task.state {
    case .open: state = "open"
    case .inProgress: state = "in-progress"
    case .done: state = "done"
    case .cancelled: state = "cancelled"
    case .postponed: state = "postponed"
    }
    let label: String
    switch group {
    case .overdue: label = "overdue"
    case .today: label = "today"
    case .day(let date): label = date.description
    case .all: label = "all"
    case .priority(let priority): label = "priority-\(priority.token.count)"
    }
    var item: [String: JSONValue] = [
        "path": .string(indexed.notePath), "line": .int(indexed.line + 1), "state": .string(state),
        "text": .string(task.text), "group": .string(label), "tags": .array(task.tags.map { .string($0) }),
    ]
    if let due = task.due { item["due"] = .string(due.date.description + (due.time.map { " \($0)" } ?? "")) }
    if let priority = task.priority { item["priority"] = .string(["low", "medium", "high"][priority.rawValue - 1]) }
    if let done = task.completedOn { item["done"] = .string(done.description) }
    return .object(item)
}

// MARK: - propose_edit and create_note

private func lineEndings(_ text: String) -> String {
    text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
}

/// Writes the change at once and reports why it could not be written to the model.
private func writeChange(
    _ config: VaultToolsConfiguration, kind: ProposalKind, path: String, summary: String,
    texts: (base: String, proposed: String)
) async throws -> EditProposal {
    do {
        return try await config.proposals.write(
            kind: kind, path: path, summary: summary, base: texts.base, proposed: texts.proposed)
    } catch ProposalError.conflict {
        throw ToolError(
            kind == .create
                ? "A note with this path appeared meanwhile. Nothing was written."
                : "The note changed meanwhile. Nothing was written. Read the note again and repeat the change.")
    } catch ProposalError.notAllowed {
        throw ToolError("This path is not available to the agent.")
    } catch {
        throw ToolError("The note cannot be written.")
    }
}

private func proposeEditTool(_ config: VaultToolsConfiguration) -> AgentTool {
    AgentTool(
        spec: ToolSpec(
            name: "propose_edit",
            description:
                "Changes an existing note: 'old_text' (it must occur exactly once in the note, copy it from "
                + "read_note) is replaced with 'new_text' (may be empty to delete). The change is written at once and "
                + "the user sees the diff. Make several small changes instead of one big one.",
            inputSchema: schema(
                [
                    "path": ["type": "string", "description": "Vault-relative path of an existing note."],
                    "old_text": ["type": "string", "minLength": 1],
                    "new_text": ["type": "string"],
                    "summary": ["type": "string", "description": "One sentence: what the change does and why."],
                ], required: ["path", "old_text", "new_text", "summary"]))
    ) { input in
        let arguments = try ToolArguments(input, allowed: ["path", "old_text", "new_text", "summary"])
        let path = try config.access.normalizedPath(try arguments.requiredString("path"))
        let old = lineEndings(try arguments.requiredString("old_text"))
        let new = lineEndings(try arguments.requiredString("new_text"))
        let summary = String(try arguments.requiredString("summary").prefix(500))
        guard !old.isEmpty else { throw ToolError("'old_text' must not be empty.") }
        guard old != new else { throw ToolError("'old_text' and 'new_text' are the same.") }

        let base = NoteText.normalized(try config.access.readText(path, maxBytes: config.maxFileBytes))
        var matches = 0
        var searchRange = base.startIndex..<base.endIndex
        var found: Range<String.Index>?
        while let range = base.range(of: old, range: searchRange) {
            matches += 1
            found = range
            if matches > 1 { break }
            searchRange = range.upperBound..<base.endIndex
        }
        guard matches == 1, let found else {
            throw ToolError(
                matches == 0
                    ? "'old_text' was not found in the note. Read the note again and copy the passage exactly."
                    : "'old_text' occurs more than once. Include more surrounding text to make it unique.")
        }
        var proposed = base
        proposed.replaceSubrange(found, with: new)
        proposed = NoteText.normalized(proposed)
        guard proposed.count <= config.maxProposalCharacters else { throw ToolError("The result would be too large.") }
        let written = try await writeChange(
            config, kind: .edit, path: path, summary: summary, texts: (base, proposed))
        return ToolOutput("The note was changed.", proposal: written, notePaths: [path])
    }
}

private func createNoteTool(_ config: VaultToolsConfiguration) -> AgentTool {
    AgentTool(
        spec: ToolSpec(
            name: "create_note",
            description:
                "Creates a new Markdown note. The path must not exist yet. The note is written at once and the user "
                + "sees its text.",
            inputSchema: schema(
                [
                    "path": ["type": "string", "description": "Vault-relative path ending with '.md'."],
                    "content": ["type": "string", "description": "The whole Markdown text of the note."],
                    "summary": ["type": "string", "description": "One sentence: what the note is for."],
                ], required: ["path", "content", "summary"]))
    ) { input in
        let arguments = try ToolArguments(input, allowed: ["path", "content", "summary"])
        let path = try config.access.normalizedPath(try arguments.requiredString("path"))
        let content = NoteText.normalized(lineEndings(try arguments.requiredString("content")))
        let summary = String(try arguments.requiredString("summary").prefix(500))
        guard AgentNoteAccess.isMarkdown(path), !AgentNoteAccess.isLocked(path) else {
            throw ToolError("The path must end with '.md'.")
        }
        guard config.access.canUse(path) else { throw ToolError("This path is not available to the agent.") }
        guard !content.isEmpty else { throw ToolError("The content must not be empty.") }
        guard content.count <= config.maxProposalCharacters else { throw ToolError("The note would be too large.") }
        do {
            _ = try config.access.vault.readNote(at: path)
            throw ToolError("A note with this path already exists. Use propose_edit to change it.")
        } catch VaultError.notFound {
            // Free, as it should be.
        } catch let error as ToolError {
            throw error
        } catch {
            throw ToolError("This path is not available to the agent.")
        }
        let written = try await writeChange(
            config, kind: .create, path: path, summary: summary, texts: ("", content))
        return ToolOutput("The note was created.", proposal: written)
    }
}
