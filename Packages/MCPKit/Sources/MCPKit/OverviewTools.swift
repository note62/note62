import Foundation
import IndexKit
import TasksKit
import VaultKit

// The lists the app shows beside the notes (#1046): the notes edited last, the favorites, the counts of the day and the
// journals. They follow the order and the rules of the app, without what an agent does not see.

// MARK: - list_recent_notes

/// How many notes "Recent" of the app shows.
private let recentLimit = 15

func recentNotesTool(_ configuration: NoteToolsConfiguration, _ access: NoteAccess) -> MCPTool {
    MCPTool(
        name: "list_recent_notes", title: "Recent notes",
        description: "The notes edited last, the newest first, like Recent in the app. Locked notes are left out.",
        inputSchema: objectSchema([
            "limit": [
                "type": "integer", "minimum": 1, "maximum": .int(configuration.maxLimit),
                "description": "The most notes to return (default \(recentLimit)).",
            ]
        ]),
        outputSchema: OutputSchema.recentNotes
    ) { arguments in
        try arguments.requireOnly(["limit"])
        let limit = try arguments.int("limit", in: 1...configuration.maxLimit) ?? recentLimit
        var found: [RecentlyEditedNote] = []
        // The index also knows what is left out here, so it is asked for more until there is enough.
        var depth = limit * 2
        while true {
            try Task.checkCancellation()
            let rows = try await configuration.index.recentlyEdited(limit: depth)
            found = Array(rows.lazy.filter { access.canReveal($0.path) }.prefix(limit))
            if found.count == limit || rows.count < depth { break }
            depth *= 4
        }
        var items: [JSONValue] = []
        for note in found {
            var item = try await listed(note.path, configuration)
            item["modified"] = .string(note.modified.isoString)
            items.append(.object(item))
        }
        return pageResult(items, next: nil, structuredOnly: ["link"])
    }
}

// MARK: - list_favorites

func favoritesTool(_ configuration: NoteToolsConfiguration, _ access: NoteAccess) -> MCPTool {
    MCPTool(
        name: "list_favorites", title: "Favorites",
        description:
            "The favorites of the vault in the order of the app. A favorite is a note or another file the app edits "
            + "('kind'). Locked notes are left out.",
        inputSchema: objectSchema([
            "limit": Paging.limitProperty(configuration), "cursor": Paging.cursorProperty,
        ]),
        outputSchema: OutputSchema.favorites
    ) { arguments in
        try arguments.requireOnly(["limit", "cursor"])
        let paging = try Paging(arguments, configuration: configuration)
        let list: FavoritesList
        switch FavoritesStore(vault: configuration.vault).read() {
        case .missing: list = FavoritesList()
        case .list(let stored): list = stored
        case .invalid: throw ToolError("The favorites of this vault cannot be read (.note62/favorites.json).")
        }
        let visible = FavoritesList(paths: list.paths.filter(access.canReveal))
        var modified: [String: Date] = [:]
        for path in visible.paths {
            let url = configuration.vault.rootURL.appendingPathComponent(path)
            modified[path] =
                (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
        }
        let (page, next) = paging.slice(visible.sorted(by: configuration.favoriteOrder(), modified: modified))
        var items: [JSONValue] = []
        for path in page {
            var item = try await listed(path, configuration)
            item["kind"] = .string(NoteAccess.isNote(path) ? "note" : "file")
            item["modified"] = modified[path].map { .string($0.isoString) }
            items.append(.object(item))
        }
        return pageResult(items, next: next, structuredOnly: ["link"])
    }
}

/// What both lists say about a file.
private func listed(_ path: String, _ configuration: NoteToolsConfiguration) async throws -> [String: JSONValue] {
    let file = VaultPath.name(of: path)
    let name = NoteAccess.isNote(file) ? String(file.dropLast(3)) : file
    let note = try await configuration.index.note(atPath: path)
    var item: [String: JSONValue] = [
        "path": .string(path), "title": .string(note?.title ?? name), "name": .string(name),
    ]
    item["link"] = configuration.link(noteID: note?.stableID)
    return item
}

// MARK: - count_tasks

func countTasksTool(_ configuration: NoteToolsConfiguration, _ access: NoteAccess) -> MCPTool {
    MCPTool(
        name: "count_tasks", title: "Task counts of the day",
        description:
            "How many tasks are due today ('dueToday', without the overdue ones), 'overdue' and done today "
            + "('doneToday'), counted like the task views of the app. Use list_tasks for the tasks themselves.",
        inputSchema: objectSchema([:]),
        outputSchema: OutputSchema.taskCounts
    ) { arguments in
        try arguments.requireOnly([])
        let context = try taskContext(arguments, configuration)
        // The counts of the index include what an agent does not see, so the visible tasks are counted.
        var visible: [String: Bool] = [:]
        func count(_ groups: [IndexedTaskGroup]) -> Int {
            groups.flatMap(\.tasks).count { task in
                if let known = visible[task.notePath] { return known }
                let shown = access.canReveal(task.notePath)
                visible[task.notePath] = shown
                return shown
            }
        }
        let due = try await configuration.index.tasks(TaskQuery(view: .today), context: context)
        var doneToday = TaskQuery(view: .done)
        doneToday.doneDays = 1
        // The view also shows tasks done on a later day, in a time zone ahead.
        let done = try await configuration.index.tasks(doneToday, context: context).map { group in
            var group = group
            group.tasks.removeAll { $0.task.completedOn != context.today }
            return group
        }
        return ToolOutput([
            "today": .string(context.today.description),
            "dueToday": .int(count(due.filter { $0.kind == .today })),
            "overdue": .int(count(due.filter { $0.kind == .overdue })),
            "doneToday": .int(count(done)),
        ])
    }
}

// MARK: - list_journals

func listJournalsTool(_ configuration: NoteToolsConfiguration, _ access: NoteAccess) -> MCPTool {
    MCPTool(
        name: "list_journals", title: "Journals",
        description:
            "The journals of the vault that are available to you, by name. The notes of an 'open' one can be read "
            + "like others, below its 'path'.",
        inputSchema: objectSchema([
            "limit": Paging.limitProperty(configuration), "cursor": Paging.cursorProperty,
        ]),
        outputSchema: OutputSchema.journals
    ) { arguments in
        try arguments.requireOnly(["limit", "cursor"])
        let paging = try Paging(arguments, configuration: configuration)
        let journals = try visibleJournals(configuration, access)
        let (page, next) = paging.slice(journals)
        let items = page.map { journal -> JSONValue in
            var item: [String: JSONValue] = [
                "id": .string(JournalStore.identifier(for: journal.path)),
                "name": .string(VaultPath.name(of: journal.path)), "state": .string(journal.state.rawValue),
            ]
            if journal.state == .open { item["path"] = .string(journal.path) }
            return .object(item)
        }
        return pageResult(items, next: next)
    }
}

struct VisibleJournal {
    enum State: String {
        /// Agents may read it.
        case open
        /// Its switch for agents is off.
        case closed
        /// It is protected with the password.
        case locked
    }

    var path: String
    var state: State
}

/// The journals the caller may know about, by name: the ones open to agents, and with
/// ``NoteToolsConfiguration/mayAddToJournals`` the others too. Never one in an excluded folder.
func visibleJournals(_ configuration: NoteToolsConfiguration, _ access: NoteAccess) throws -> [VisibleJournal] {
    try access.requireReadableJournals()
    let vault = configuration.vault
    let protected = try ProtectedFolders(vault: vault)
    return JournalStore(vault: vault).marks().journals.compactMap { journal -> VisibleJournal? in
        var isFolder: ObjCBool = false
        let folder = vault.rootURL.appendingPathComponent(journal.path, isDirectory: true)
        guard !access.isExcluded(journal.path, isDirectory: true),
            FileManager.default.fileExists(atPath: folder.path, isDirectory: &isFolder), isFolder.boolValue
        else { return nil }
        let isOpen = !access.isHidden(journal.path, isDirectory: true)
        guard isOpen || configuration.mayAddToJournals else { return nil }
        let state: VisibleJournal.State =
            isOpen ? .open : protected.contains(journal.path) ? .locked : .closed
        return VisibleJournal(path: journal.path, state: state)
    }
    .sorted {
        let names = VaultPath.name(of: $0.path).localizedStandardCompare(VaultPath.name(of: $1.path))
        return names == .orderedSame ? $0.path < $1.path : names == .orderedAscending
    }
}
