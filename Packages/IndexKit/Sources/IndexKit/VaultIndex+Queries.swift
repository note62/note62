import Foundation
import GRDB
import TasksKit
import VaultKit

let noteColumns = "n.uid, n.path, n.title, n.mtime, n.size, n.hash, n.frontmatter, n.stable_id"

func makeNote(_ row: Row) -> IndexedNote {
    IndexedNote(
        id: UUID(uuidString: row["uid"]) ?? UUID(), path: row["path"], title: row["title"],
        modified: Date(timeIntervalSince1970: row["mtime"]), size: row["size"], hash: row["hash"],
        frontmatterJSON: row["frontmatter"], stableID: row["stable_id"])
}

/// A task of a note as the view sees it.
private struct TaskKey: Hashable {
    var path: String
    var task: TaskItem
}

extension VaultIndex {
    // MARK: Notes

    public func note(id: UUID) async throws -> IndexedNote? {
        let key = id.uuidString.lowercased()
        return try await read { db in
            try Row.fetchOne(db, sql: "SELECT \(noteColumns) FROM notes n WHERE n.uid = ?", arguments: [key])
                .map(makeNote)
        }
    }

    /// The note with the shared stable ID `id` (the `id` of the frontmatter as written, docs/02). When several notes
    /// have it (a file copied outside the app), the one whose path key sorts first by its bytes wins: every device that
    /// sees the same files picks the same note. The app leaves the others as they are.
    public func note(stableID id: String) async throws -> IndexedNote? {
        try await notes(stableID: id).first
    }

    /// Every note with the shared stable ID `id`, the winner (see ``note(stableID:)``) first.
    public func notes(stableID id: String) async throws -> [IndexedNote] {
        try await read { db in
            try Row.fetchAll(
                db, sql: "SELECT \(noteColumns) FROM notes n WHERE n.stable_id = ? ORDER BY n.path_key",
                arguments: [id]
            ).map(makeNote)
        }
    }

    public func note(atPath path: String) async throws -> IndexedNote? {
        let key = Keys.path(path)
        return try await read { db in
            try Row.fetchOne(db, sql: "SELECT \(noteColumns) FROM notes n WHERE n.path_key = ?", arguments: [key])
                .map(makeNote)
        }
    }

    /// All notes (or the notes in a folder and below it), by path.
    public func notes(inFolder folder: String? = nil) async throws -> [IndexedNote] {
        let region = Region(path: folder ?? "", subtree: true)
        return try await read { db in
            let (condition, arguments) = region.sqlCondition(column: "n.path_key")
            return try Row.fetchAll(
                db, sql: "SELECT \(noteColumns) FROM notes n WHERE \(condition) ORDER BY n.path_key",
                arguments: arguments
            ).map(makeNote)
        }
    }

    public func headings(ofNote id: UUID) async throws -> [IndexedHeading] {
        let key = id.uuidString.lowercased()
        return try await read { db in
            try Row.fetchAll(
                db,
                sql: """
                    SELECT h.level, h.text, h.line FROM headings h JOIN notes n ON n.id = h.note_id
                    WHERE n.uid = ? ORDER BY h.ordinal
                    """, arguments: [key]
            ).map { IndexedHeading(level: $0["level"], text: $0["text"], line: $0["line"]) }
        }
    }

    public func attachments() async throws -> [IndexedAttachment] {
        try await read { db in
            try Row.fetchAll(db, sql: "SELECT path, name, size, mtime, kind FROM attachments ORDER BY path_key")
                .map {
                    IndexedAttachment(
                        path: $0["path"], name: $0["name"], size: $0["size"],
                        modified: Date(timeIntervalSince1970: $0["mtime"]), kind: $0["kind"])
                }
        }
    }

    /// The notes that use the attachment at `path` (a wikilink, a Markdown link or an embed), once each, by path. Locked
    /// notes and notes the vault excludes are not in the index, so they are not here either.
    public func notesUsing(attachment path: String) async throws -> [IndexedNote] {
        try await read { db in
            try Row.fetchAll(
                db,
                sql: """
                    SELECT \(noteColumns) FROM notes n
                    WHERE n.id IN (
                      SELECT l.from_note FROM links l JOIN attachments a ON a.path = l.target_attachment
                      WHERE a.path_key = ?)
                    ORDER BY n.path_key
                    """, arguments: [Keys.path(path)]
            ).map { makeNote($0) }
        }
    }

    // MARK: Search

    /// Full text search over titles and bodies. Case and diacritics do not matter (`ukol` finds `Úkol`), all words
    /// must be in the note, `"quoted words"` are a phrase. With `prefixLast` the last word may be unfinished
    /// (search as you type).
    ///
    /// - Parameters:
    ///   - folder: only notes in this folder and below.
    ///   - offset: the number of best hits to skip, to read further results in batches.
    ///   - allow: asked for the path of every hit; a note it refuses is skipped before `limit` and `offset` count (one
    ///     cursor reads until enough notes are accepted), so refused notes do not take the places of the others.
    public func search(
        _ query: String, limit: Int = 50, offset: Int = 0, folder: String? = nil, prefixLast: Bool = true,
        allow: (@Sendable (String) -> Bool)? = nil
    ) async throws -> [SearchHit] {
        guard let match = FTSQuery.match(query, prefixLast: prefixLast), limit > 0, offset >= 0 else { return [] }
        let region = Region(path: folder ?? "", subtree: true)
        let builder = SnippetBuilder(query: query, prefixLast: prefixLast)
        let excerptWords = SnippetBuilder.windowTokens(for: query)
        return try await read { db in
            let (condition, arguments) = region.sqlCondition(column: "n.path_key")
            let sizeLimit = builder == nil ? Int.max : Self.longNoteBytes
            var all: StatementArguments = [sizeLimit, match]
            all += arguments
            // SQLite makes `snippet()` for the returned rows only; for a long note the CASE leaves it out (NULL) and
            // `SnippetBuilder` makes the snippet below.
            let select = """
                SELECT \(noteColumns), notes_fts.rowid AS fts_id, bm25(notes_fts, 5.0, 1.0) AS rank,
                  CASE WHEN n.size > ? THEN NULL
                    ELSE snippet(notes_fts, -1, char(2), char(3), '…', \(excerptWords)) END AS snippet
                FROM notes_fts JOIN notes n ON n.id = notes_fts.rowid
                WHERE notes_fts MATCH ? AND \(condition) ORDER BY rank, n.path_key
                """
            func hit(_ row: Row, snippet ready: String?) throws -> SearchHit {
                let marked = try ready ?? Self.longNoteSnippet(db, row: row, builder: builder)
                return SearchHit(note: makeNote(row), snippet: FTSQuery.snippet(marked), rank: row["rank"])
            }
            if let allow {
                // The ranked notes are read without a snippet (one cursor, until enough accepted notes are found;
                // refused ones are skipped before the limit and the offset count), and the snippets are made for
                // the accepted ones only: `snippet()` is costly, and with no SQL limit SQLite would make it for
                // every match before it returns the first row.
                let ranking = """
                    SELECT \(noteColumns), notes_fts.rowid AS fts_id, bm25(notes_fts, 5.0, 1.0) AS rank
                    FROM notes_fts JOIN notes n ON n.id = notes_fts.rowid
                    WHERE notes_fts MATCH ? AND \(condition) ORDER BY rank, n.path_key
                    """
                var rankingArguments: StatementArguments = [match]
                rankingArguments += arguments
                var accepted: [Row] = []
                var skipped = 0
                let cursor = try Row.fetchCursor(db, sql: ranking, arguments: rankingArguments)
                while accepted.count < limit, let row = try cursor.next() {
                    guard allow(row["path"]) else { continue }
                    if skipped < offset {
                        skipped += 1
                        continue
                    }
                    accepted.append(row.copy())
                }
                return try accepted.map { row in
                    let ready = try String.fetchOne(
                        db,
                        sql: """
                            SELECT CASE WHEN n.size > ? THEN NULL
                              ELSE snippet(notes_fts, -1, char(2), char(3), '…', \(excerptWords)) END
                            FROM notes_fts JOIN notes n ON n.id = notes_fts.rowid
                            WHERE notes_fts MATCH ? AND notes_fts.rowid = ?
                            """, arguments: [sizeLimit, match, row["fts_id"] as Int64])
                    return try hit(row, snippet: ready)
                }
            }
            all += [limit, offset]
            let rows = try Row.fetchAll(db, sql: select + " LIMIT ? OFFSET ?", arguments: all)
            return try rows.map { try hit($0, snippet: $0["snippet"]) }
        }
    }

    /// Notes longer than this (bytes of the file) get their snippet from `SnippetBuilder`: `snippet()` of SQLite takes
    /// seconds on a note of 1 MB when the query matches many words.
    static let longNoteBytes = 16 * 1024

    private static func longNoteSnippet(_ db: Database, row: Row, builder: SnippetBuilder?) throws -> String {
        let id: Int64 = row["fts_id"]
        let body = try String.fetchOne(db, sql: "SELECT body FROM notes_fts WHERE rowid = ?", arguments: [id]) ?? ""
        guard let builder else { return "" }
        if let marked = builder.snippet(in: body) { return marked }
        // The words are only in the title (or the folding of SQLite and ours differ): show the title or the start.
        let title: String = row["title"]
        return builder.snippet(in: title) ?? builder.opening(of: body)
    }

    // MARK: Links

    private static let linkColumns = """
        l.kind, l.target_raw, l.heading, l.block_id, l.line, l.target_attachment, l.ambiguous, t.uid AS target_uid
        """

    private static func link(_ row: Row) -> IndexedLink {
        let resolution: LinkResolution
        if let uid: String = row["target_uid"], let id = UUID(uuidString: uid) {
            resolution = .note(id)
        } else if let path: String = row["target_attachment"] {
            resolution = .attachment(path)
        } else if (row["ambiguous"] as Int) != 0 {
            resolution = .ambiguous
        } else {
            resolution = .unresolved
        }
        return IndexedLink(
            kind: IndexedLinkKind(rawValue: row["kind"]) ?? .wikilink, target: row["target_raw"],
            heading: row["heading"], blockID: row["block_id"], line: row["line"], resolution: resolution)
    }

    /// The links of a note in the order of the text (external URLs are not indexed).
    public func links(fromNote id: UUID) async throws -> [IndexedLink] {
        let key = id.uuidString.lowercased()
        return try await read { db in
            try Row.fetchAll(
                db,
                sql: """
                    SELECT \(Self.linkColumns) FROM links l JOIN notes f ON f.id = l.from_note
                    LEFT JOIN notes t ON t.id = l.target_note WHERE f.uid = ? ORDER BY l.ordinal
                    """, arguments: [key]
            ).map(Self.link)
        }
    }

    /// The notes that link to a note (also with an embed), by path and position. A link of a note to itself
    /// (`[[#Heading]]`) is not a backlink.
    public func backlinks(to id: UUID) async throws -> [Backlink] {
        let key = id.uuidString.lowercased()
        return try await read { db in
            try Row.fetchAll(
                db,
                sql: """
                    SELECT \(noteColumns), \(Self.linkColumns)
                    FROM links l JOIN notes n ON n.id = l.from_note JOIN notes t ON t.id = l.target_note
                    WHERE t.uid = ? AND l.from_note != l.target_note ORDER BY n.path_key, l.ordinal
                    """, arguments: [key]
            ).map { Backlink(source: makeNote($0), link: Self.link($0)) }
        }
    }

    /// Links that point nowhere (or, with `includeAmbiguous`, also those with several equally near targets).
    public func unresolvedLinks(includeAmbiguous: Bool = false) async throws -> [Backlink] {
        try await read { db in
            try Row.fetchAll(
                db,
                sql: """
                    SELECT \(noteColumns), \(Self.linkColumns)
                    FROM links l JOIN notes n ON n.id = l.from_note LEFT JOIN notes t ON t.id = l.target_note
                    WHERE l.target_note IS NULL AND l.target_attachment IS NULL AND l.target_raw != ''
                      AND (l.ambiguous = 0 OR ?) ORDER BY n.path_key, l.ordinal
                    """, arguments: [includeAmbiguous]
            ).map { Backlink(source: makeNote($0), link: Self.link($0)) }
        }
    }

    // MARK: Tags

    /// All tags with the number of notes (by key, most frequent spelling as the name), by name.
    public func tags() async throws -> [TagCount] {
        try await read { db in
            var counts: [String: (notes: Int, names: [String: Int])] = [:]
            for row in try Row.fetchAll(
                db,
                sql: "SELECT tag, name, count(DISTINCT note_id) AS notes, count(*) AS uses FROM tags GROUP BY tag, name"
            ) {
                let tag: String = row["tag"]
                var entry = counts[tag] ?? (0, [:])
                entry.names[row["name"]] = row["uses"]
                counts[tag] = entry
            }
            let notes = try Row.fetchAll(db, sql: "SELECT tag, count(DISTINCT note_id) AS notes FROM tags GROUP BY tag")
            for row in notes { counts[row["tag"]]?.notes = row["notes"] }
            return counts.map { tag, entry in
                let name =
                    entry.names.max { ($0.value, $1.key) < ($1.value, $0.key) }?.key ?? tag
                return TagCount(tag: tag, name: name, noteCount: entry.notes)
            }.sorted { $0.tag < $1.tag }
        }
    }

    /// The number of notes that have at least one tag, in SQL.
    public func taggedNoteCount() async throws -> Int {
        try await read { db in
            try Int.fetchOne(db, sql: "SELECT count(DISTINCT note_id) FROM tags") ?? 0
        }
    }

    /// Every tag with the note that has it (one row for a note and a tag, whatever the number of uses), in one query,
    /// so the caller can leave out the notes it must not see and count the rest itself.
    public func tagUses() async throws -> [TagUse] {
        try await read { db in
            try Row.fetchAll(
                db,
                sql: """
                    SELECT t.tag AS tag, t.name AS name, n.path AS path FROM tags t JOIN notes n ON n.id = t.note_id
                    GROUP BY t.note_id, t.tag, t.name ORDER BY n.path_key, t.tag
                    """
            ).map { TagUse(tag: $0["tag"], name: $0["name"], path: $0["path"]) }
        }
    }

    /// Notes with a tag (`#area` also finds `#area/sub` with `includeSubtags`), by path.
    public func notes(taggedWith tag: String, includeSubtags: Bool = true) async throws -> [IndexedNote] {
        var key = tag.hasPrefix("#") ? String(tag.dropFirst()) : tag
        key = key.precomposedStringWithCanonicalMapping.lowercased()
        let wanted = key
        return try await read { db in
            try Row.fetchAll(
                db,
                sql: """
                    SELECT \(noteColumns) FROM notes n WHERE n.id IN (
                      SELECT note_id FROM tags WHERE tag = ? OR (? AND tag >= ? AND tag < ?))
                    ORDER BY n.path_key
                    """, arguments: [wanted, includeSubtags, wanted + "/", wanted + "0"]
            ).map(makeNote)
        }
    }

    // MARK: Tasks

    private static let taskColumns = """
        t.task_id, t.line, t.source, t.parent_line, t.subtask_count, t.done_subtask_count, t.needs_context, n.uid, n.path,
        n.stable_id
        """

    private static func indexedTask(_ row: Row) -> IndexedTask? {
        guard let item = hydrate(source: row["source"], needsContext: (row["needs_context"] as Int) != 0) else {
            return nil
        }
        return IndexedTask(
            id: row["task_id"], noteID: UUID(uuidString: row["uid"]) ?? UUID(), notePath: row["path"],
            noteStableID: row["stable_id"], line: row["line"], task: item, parentLine: row["parent_line"],
            subtaskCount: row["subtask_count"], completedSubtaskCount: row["done_subtask_count"])
    }

    /// The task as `TaskItem.parseAll` saw it in the note. The stored line alone is enough, except when it opens a
    /// `%%` comment that is closed on a later line: then a closing line is appended, which gives the same result.
    private static func hydrate(source: String, needsContext: Bool) -> TaskItem? {
        if needsContext, let task = TaskItem.parse(line: source) {
            // The line is read inside the containers it was in (quotes, the list items above an indented task) and
            // with the comment closed, like the parser of the whole note reads it.
            let (context, lines) = containerLines(prefix: task.prefix)
            let closed = TaskItem.parseAll(in: (context + [source, "%%"]).joined(separator: "\n") + "\n")
                .first { $0.lineNumber == lines }
            if let closed { return closed }
        }
        return TaskItem.parse(line: source)
    }

    /// Lines that put a task with this prefix (quote markers and indentation) into the containers it was in:
    /// the quote markers and list items that are indented by two columns each, up to the indentation of the task.
    private static func containerLines(prefix: String) -> ([String], Int) {
        let quote = prefix.lastIndex(of: ">").map { index -> String in
            var end = prefix.index(after: index)
            if end < prefix.endIndex, prefix[end] == " " { end = prefix.index(after: end) }
            return String(prefix[..<end])
        }
        let indentation = prefix.dropFirst(quote?.count ?? 0)
        var width = 0
        for character in indentation { width += character == "\t" ? 4 - width % 4 : 1 }
        guard width >= 2 else { return ([], 0) }
        let parents = (0...((width - 2) / 2)).map { (quote ?? "") + String(repeating: " ", count: 2 * $0) + "- parent" }
        return (parents, parents.count)
    }

    /// The tasks of a note in file order.
    public func tasks(inNote id: UUID) async throws -> [IndexedTask] {
        let key = id.uuidString.lowercased()
        return try await read { db in
            try Row.fetchAll(
                db,
                sql: """
                    SELECT \(Self.taskColumns) FROM tasks t JOIN notes n ON n.id = t.note_id
                    WHERE n.uid = ? ORDER BY t.line, t.ordinal
                    """, arguments: [key]
            ).compactMap(Self.indexedTask)
        }
    }

    /// Every task of the vault in the order of the notes and lines, whatever its state, but not those of the archive
    /// and the trash (``overviewConditions(folder:notes:)``). For exports (iCal) that filter by themselves; views use ``tasks(_:context:)``.
    public func allTasks() async throws -> [IndexedTask] {
        let (conditions, arguments) = overviewConditions()
        return try await read { db in
            try Row.fetchAll(
                db,
                sql: """
                    SELECT \(Self.taskColumns) FROM tasks t JOIN notes n ON n.id = t.note_id
                    WHERE \(conditions.joined(separator: " AND ")) ORDER BY n.path_key, t.line, t.ordinal
                    """, arguments: arguments
            ).compactMap(Self.indexedTask)
        }
    }

    /// A task by its identity (docs/07).
    public func task(id: String) async throws -> IndexedTask? {
        try await read { db in
            try Row.fetchOne(
                db,
                sql: "SELECT \(Self.taskColumns) FROM tasks t JOIN notes n ON n.id = t.note_id WHERE t.task_id = ?",
                arguments: [id]
            ).flatMap(Self.indexedTask)
        }
    }

    /// Evaluates a view of tasks (docs/07, "Pohledy") over the index: the same function `TasksKit` uses, so a
    /// `tasks` block, the sidebar and the widgets agree.
    public func tasks(_ query: TaskQuery, context: TaskViewContext) async throws -> [IndexedTaskGroup] {
        try await evaluate(query, context: context, prefilter: true)
    }

    /// `prefilter: false` hands every task to `evaluate`; the result must be the same (tested), the filter only
    /// saves parsing the tasks that cannot be in the view.
    func evaluate(_ query: TaskQuery, context: TaskViewContext, prefilter: Bool) async throws -> [IndexedTaskGroup] {
        var (conditions, prefiltered) =
            prefilter ? Self.taskConditions(query, context: context) : ([], StatementArguments())
        let (scope, scopeArguments) = overviewConditions(folder: query.folder)
        conditions += scope
        prefiltered += scopeArguments
        let arguments = prefiltered
        let sql = """
            SELECT \(Self.taskColumns) FROM tasks t JOIN notes n ON n.id = t.note_id
            \(conditions.isEmpty ? "" : "WHERE " + conditions.joined(separator: " AND ")) ORDER BY n.path_key, t.line, t.ordinal
            """
        let candidates: [IndexedTask] = try await read { db in
            try Row.fetchAll(db, sql: sql, arguments: arguments).compactMap(Self.indexedTask)
        }
        // The view returns the entries it was given. They are found again by the note and the parsed task (all of
        // its values, not just the text of the line, so equal lines with another meaning are told apart). Tasks
        // that are equal in everything are interchangeable for the view and keep the file order.
        var queues: [TaskKey: [IndexedTask]] = [:]
        for task in candidates { queues[TaskKey(path: task.notePath, task: task.task), default: []].append(task) }
        var next: [TaskKey: Int] = [:]
        let entries = candidates.map { TaskEntry(notePath: $0.notePath, task: $0.task) }
        return query.evaluate(entries, context: context).map { group in
            IndexedTaskGroup(
                kind: group.kind,
                tasks: group.entries.compactMap { entry in
                    let key = TaskKey(path: entry.notePath, task: entry.task)
                    let position = next[key, default: 0]
                    next[key] = position + 1
                    return queues[key].flatMap { position < $0.count ? $0[position] : nil }
                })
        }
    }

    /// A coarse filter in SQL. It may only leave out tasks that `TaskQuery.evaluate` would drop as well.
    private static func taskConditions(_ query: TaskQuery, context: TaskViewContext) -> ([String], StatementArguments) {
        var states: Set<String>
        switch query.view {
        case .done: states = ["x"]
        case .inProgress: states = ["@"]
        case .postponed: states = ["~"]
        case .noDate: states = [" "]
        default: states = [" ", "@"]
        }
        for state in query.include where state == .done || state == .cancelled { states.insert(String(state.marker)) }
        let wanted = states.sorted()
        var conditions = ["t.status IN (\(Array(repeating: "?", count: wanted.count).joined(separator: ",")))"]
        var arguments = StatementArguments(wanted)
        let today = context.today.description
        switch query.view {
        case .today, .overdue:
            conditions.append("t.due IS NOT NULL AND substr(t.due, 1, 10) <= ?")
            arguments += [today]
        case .upcoming:
            conditions.append("t.due IS NOT NULL AND substr(t.due, 1, 10) > ?")
            arguments += [today]
        case .noDate:
            conditions.append("t.due IS NULL")
        case .done:
            if let start = context.today.adding(days: 1 - max(query.doneDays, 1)) {
                conditions.append("t.done_date IS NOT NULL AND t.done_date >= ?")
                arguments += [start.description]
            }
        case .inProgress, .postponed, .tag:
            break
        }
        if let priority = query.priority {
            conditions.append("t.priority = ?")
            arguments += [priority.rawValue]
        }
        if let folder = normalizedFolder(query.folder) {
            let (condition, folderArguments) = Region(path: folder, subtree: true).sqlCondition(column: "n.path_key")
            conditions.append(condition)
            arguments += folderArguments
        }
        return (conditions, arguments)
    }

    /// The folder of a query the way `TasksKit` reads it (`TaskQuery.evaluate`): leading, trailing and repeated `/`
    /// are dropped, `/` and an empty folder mean the whole vault, the rest is in NFC. (`TasksKit` keeps its
    /// function private.)
    static func normalizedFolder(_ folder: String?) -> String? {
        guard let folder else { return nil }
        let trimmed = folder.split(separator: "/", omittingEmptySubsequences: true).joined(separator: "/")
        return trimmed.isEmpty ? nil : trimmed.precomposedStringWithCanonicalMapping
    }

    // MARK: Diagnostics

    public func issues() async throws -> [IndexIssue] {
        try await read { db in
            try Row.fetchAll(db, sql: "SELECT path, kind, message FROM issues ORDER BY path_key, kind").compactMap {
                guard let kind = IndexIssue.Kind(rawValue: $0["kind"]) else { return nil }
                return IndexIssue(path: $0["path"], kind: kind, message: $0["message"])
            }
        }
    }

    public func stats() async throws -> IndexStats {
        try await read { db in
            func count(_ sql: String) throws -> Int { try Int.fetchOne(db, sql: sql) ?? 0 }
            return IndexStats(
                notes: try count("SELECT count(*) FROM notes"),
                attachments: try count("SELECT count(*) FROM attachments"),
                links: try count("SELECT count(*) FROM links"),
                unresolvedLinks: try count(
                    "SELECT count(*) FROM links WHERE target_note IS NULL AND target_attachment IS NULL AND target_raw != ''"
                ),
                tags: try count("SELECT count(DISTINCT tag) FROM tags"),
                tasks: try count("SELECT count(*) FROM tasks"),
                issues: try count("SELECT count(*) FROM issues"))
        }
    }
}

/// Builds the `MATCH` expression of FTS5 from what a user types.
enum FTSQuery {
    /// The words and phrases of what a user typed.
    static func terms(_ input: String) -> [(text: String, phrase: Bool)] {
        var terms: [(text: String, phrase: Bool)] = []
        var current = ""
        var inQuote = false
        func flush(phrase: Bool) {
            let text = current.precomposedStringWithCanonicalMapping.trimmingCharacters(in: .whitespacesAndNewlines)
            current = ""
            let hasContent = text.unicodeScalars.contains {
                $0.properties.isAlphabetic || $0.properties.numericType != nil
            }
            if hasContent { terms.append((text, phrase)) }
        }
        for character in input {
            if character == "\"" {
                flush(phrase: inQuote)
                inQuote.toggle()
            } else if character.isWhitespace && !inQuote {
                flush(phrase: false)
            } else {
                current.append(character)
            }
        }
        flush(phrase: inQuote)
        return terms
    }

    static func match(_ input: String, prefixLast: Bool) -> String? {
        let terms = terms(input)
        guard !terms.isEmpty else { return nil }
        return terms.enumerated().map { offset, term in
            // The same form as the stored text: a run of characters without spaces becomes a phrase of them.
            let quoted = "\"" + IndexText.stored(term.text).replacingOccurrences(of: "\"", with: "\"\"") + "\""
            return prefixLast && offset == terms.count - 1 && !term.phrase ? quoted + "*" : quoted
        }.joined(separator: " ")
    }

    /// Splits SQLite's snippet at the markers (`char(2)` ... `char(3)`) into text and ranges, and gives the text back
    /// as it was written, without what the index puts into it (`IndexText`).
    static func snippet(_ marked: String) -> Snippet {
        var text = ""
        var offsets: [Range<Int>] = []
        var open: Int?
        for character in DotlessI.restored(marked) {
            if character == "\u{2}" {
                open = text.utf8.count
            } else if character == "\u{3}" {
                if let start = open { offsets.append(start..<text.utf8.count) }
                open = nil
            } else if character != Character(UnspacedText.separator) {
                text.append(character)
            }
        }
        let utf8 = text.utf8
        let ranges = offsets.map {
            utf8.index(utf8.startIndex, offsetBy: $0.lowerBound)..<utf8.index(utf8.startIndex, offsetBy: $0.upperBound)
        }
        return Snippet(text: text, highlights: ranges)
    }
}
