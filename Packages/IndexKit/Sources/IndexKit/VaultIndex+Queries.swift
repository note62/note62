import Foundation
import GRDB
import TasksKit
import VaultKit

private let noteColumns = "n.uid, n.path, n.title, n.mtime, n.size, n.hash, n.frontmatter"

private func makeNote(_ row: Row) -> IndexedNote {
    IndexedNote(
        id: UUID(uuidString: row["uid"]) ?? UUID(), path: row["path"], title: row["title"],
        modified: Date(timeIntervalSince1970: row["mtime"]), size: row["size"], hash: row["hash"],
        frontmatterJSON: row["frontmatter"])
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

    // MARK: Search

    /// Full text search over titles and bodies. Case and diacritics do not matter (`ukol` finds `Úkol`), all words
    /// must be in the note, `"quoted words"` are a phrase. With `prefixLast` the last word may be unfinished
    /// (search as you type).
    ///
    /// - Parameter folder: only notes in this folder and below.
    public func search(
        _ query: String, limit: Int = 50, folder: String? = nil, prefixLast: Bool = true
    ) async throws -> [SearchHit] {
        guard let match = FTSQuery.match(query, prefixLast: prefixLast), limit > 0 else { return [] }
        let region = Region(path: folder ?? "", subtree: true)
        return try await read { db in
            let (condition, arguments) = region.sqlCondition(column: "n.path_key")
            var all: StatementArguments = [match]
            all += arguments
            all += [limit]
            let rows = try Row.fetchAll(
                db,
                sql: """
                    SELECT \(noteColumns), bm25(notes_fts, 5.0, 1.0) AS rank,
                      snippet(notes_fts, -1, char(2), char(3), '…', 16) AS snippet
                    FROM notes_fts JOIN notes n ON n.id = notes_fts.rowid
                    WHERE notes_fts MATCH ? AND \(condition) ORDER BY rank, n.path_key LIMIT ?
                    """, arguments: all)
            return rows.map {
                SearchHit(note: makeNote($0), snippet: FTSQuery.snippet($0["snippet"] ?? ""), rank: $0["rank"])
            }
        }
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
                    WHERE l.target_note IS NULL AND l.target_attachment IS NULL AND l.target_key != ''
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
        t.task_id, t.line, t.source, t.parent_line, t.subtask_count, t.done_subtask_count, n.uid, n.path
        """

    private static func indexedTask(_ row: Row) -> IndexedTask? {
        guard let item = TaskItem.parse(line: row["source"]) else { return nil }
        return IndexedTask(
            id: row["task_id"], noteID: UUID(uuidString: row["uid"]) ?? UUID(), notePath: row["path"],
            line: row["line"], task: item, parentLine: row["parent_line"], subtaskCount: row["subtask_count"],
            completedSubtaskCount: row["done_subtask_count"])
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
        var states: Set<String>
        switch query.view {
        case .done: states = ["x"]
        case .inProgress: states = ["@"]
        case .noDate: states = [" "]
        default: states = [" ", "@"]
        }
        for state in query.include where state == .done || state == .cancelled { states.insert(String(state.marker)) }
        let wanted = states.sorted()
        // A coarse filter in SQL, so that only the tasks that can be in the view are parsed; `evaluate` decides.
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
        case .inProgress, .tag:
            break
        }
        if let priority = query.priority {
            conditions.append("t.priority = ?")
            arguments += [priority.rawValue]
        }
        if let folder = query.folder, !folder.isEmpty {
            let (condition, folderArguments) = Region(path: folder, subtree: true).sqlCondition(column: "n.path_key")
            conditions.append(condition)
            arguments += folderArguments
        }
        let sql = """
            SELECT \(Self.taskColumns) FROM tasks t JOIN notes n ON n.id = t.note_id
            WHERE \(conditions.joined(separator: " AND ")) ORDER BY n.path_key, t.line, t.ordinal
            """
        let finalArguments = arguments
        let candidates: [IndexedTask] = try await read { db in
            try Row.fetchAll(db, sql: sql, arguments: finalArguments).compactMap(Self.indexedTask)
        }
        // A parsed task has line 0 and the view orders equal tasks as it received them, so the candidates go in
        // file order and the results are mapped back by note and text, first come first served.
        var queues: [String: [IndexedTask]] = [:]
        for task in candidates { queues["\(task.notePath)\u{0}\(task.task.source)", default: []].append(task) }
        var next: [String: Int] = [:]
        let entries = candidates.map { TaskEntry(notePath: $0.notePath, task: $0.task) }
        return query.evaluate(entries, context: context).map { group in
            IndexedTaskGroup(
                kind: group.kind,
                tasks: group.entries.compactMap { entry in
                    let key = "\(entry.notePath)\u{0}\(entry.task.source)"
                    let position = next[key, default: 0]
                    next[key] = position + 1
                    return queues[key].flatMap { position < $0.count ? $0[position] : nil }
                })
        }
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
                    "SELECT count(*) FROM links WHERE target_note IS NULL AND target_attachment IS NULL AND target_key != ''"
                ),
                tags: try count("SELECT count(DISTINCT tag) FROM tags"),
                tasks: try count("SELECT count(*) FROM tasks"),
                issues: try count("SELECT count(*) FROM issues"))
        }
    }
}

/// Builds the `MATCH` expression of FTS5 from what a user types.
enum FTSQuery {
    static func match(_ input: String, prefixLast: Bool) -> String? {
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
        guard !terms.isEmpty else { return nil }
        return terms.enumerated().map { offset, term in
            let quoted = "\"" + term.text.replacingOccurrences(of: "\"", with: "\"\"") + "\""
            return prefixLast && offset == terms.count - 1 && !term.phrase ? quoted + "*" : quoted
        }.joined(separator: " ")
    }

    /// Splits SQLite's snippet at the markers (`char(2)` ... `char(3)`) into text and ranges.
    static func snippet(_ marked: String) -> Snippet {
        var text = ""
        var offsets: [Range<Int>] = []
        var open: Int?
        for character in marked {
            if character == "\u{2}" {
                open = text.utf8.count
            } else if character == "\u{3}" {
                if let start = open { offsets.append(start..<text.utf8.count) }
                open = nil
            } else {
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
