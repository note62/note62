import Foundation
import GRDB
import TasksKit
import VaultKit

/// One note to write in a transaction.
struct NoteWrite: Sendable {
    enum Kind: Sendable {
        /// The note was read and parsed.
        case parsed(ParsedNote)
        /// Same content (hash), only the file's mtime or size changed.
        case unchanged(path: String, mtime: Double, size: Int)
        /// The file cannot be indexed. An existing record of the path is removed.
        case problem(path: String, kind: IndexIssue.Kind, message: String, mtime: Double, size: Int)
    }

    var kind: Kind
    /// The identity to give a note that is new in the index (set when the app reported a move).
    var forceUID: String?
    /// Task ids the app passed for lines of this note.
    var hints: [Int: String] = [:]
}

/// A task as stored in the index.
struct StoredTask {
    var id: String
    var columns: TaskColumns
    var line: Int
}

/// What a transaction learned that later steps of the run need.
struct WriteState {
    /// Name keys of notes, aliases and files that appeared, disappeared or changed: links with these keys are
    /// resolved again.
    var affectedKeys = Set<String>()
    var newLinkIDs: [Int64] = []
    var report = IndexReport()
}

/// All writes of the index. Every function runs inside the caller's transaction, so a failure leaves nothing
/// half written.
enum IndexWriter {
    // MARK: Notes

    static func apply(_ write: NoteWrite, db: Database, now: Double, state: inout WriteState) throws {
        switch write.kind {
        case .unchanged(let path, let mtime, let size):
            try db.run(
                "UPDATE notes SET mtime = ?, size = ? WHERE path_key = ?",
                [mtime, size, Keys.path(path)])
        case .problem(let path, let kind, let message, let mtime, let size):
            let key = Keys.path(path)
            // An invalid file or a link is no note any more; a file that only cannot be read now keeps its record
            // (its content is not known to be gone, and it is read again when it changes).
            let existing = try Row.fetchOne(db, sql: "SELECT id FROM notes WHERE path_key = ?", arguments: [key])
            if kind != .unreadable, let existing {
                try removeNote(rowID: existing["id"], db: db, now: now, state: &state)
                state.report.removed += 1
            }
            try db.run("DELETE FROM issues WHERE path_key = ? AND mtime IS NOT NULL", [key])
            try db.run(
                "INSERT OR REPLACE INTO issues(path_key, path, kind, message, mtime, size) VALUES (?,?,?,?,?,?)",
                [key, path, kind.rawValue, message, mtime, size])
            state.report.problems += 1
        case .parsed(let note):
            try upsert(note, write: write, db: db, now: now, state: &state)
        }
    }

    /// The title and the body for the full text search. A title can be the name of a file, which macOS may keep
    /// decomposed; a Korean syllable would not be found then (the body is composed by the parser).
    private static func insertText(of note: ParsedNote, rowID: Int64, db: Database) throws {
        try db.run(
            "INSERT INTO notes_fts(rowid, title, body) VALUES (?,?,?)",
            [rowID, IndexText.stored(note.title.precomposedStringWithCanonicalMapping), IndexText.stored(note.body)])
    }

    private static func upsert(
        _ note: ParsedNote, write: NoteWrite, db: Database, now: Double, state: inout WriteState
    ) throws {
        let pathKey = Keys.path(note.path)
        let nameKey = Keys.name(of: note.path)
        let existing = try Row.fetchOne(
            db, sql: "SELECT id, uid, name_key FROM notes WHERE path_key = ?", arguments: [pathKey])
        let rowID: Int64
        let uid: String
        if let existing {
            rowID = existing["id"]
            uid = existing["uid"]
            state.affectedKeys.insert(existing["name_key"])
            try removeAliases(rowID: rowID, db: db, state: &state)
            for table in ["headings", "links", "tags", "badges"] {
                try db.run("DELETE FROM \(table) WHERE \(table == "links" ? "from_note" : "note_id") = ?", [rowID])
            }
            try db.run("DELETE FROM notes_fts WHERE rowid = ?", [rowID])
            try db.run(
                """
                UPDATE notes SET path = ?, path_fold = ?, name_key = ?, title = ?, mtime = ?, size = ?, hash = ?,
                  frontmatter = ?, stable_id = ?, local_tasks = ? WHERE id = ?
                """,
                [
                    note.path, Keys.fold(path: note.path), nameKey, note.title, note.mtime, note.size, note.hash,
                    note.frontmatterJSON, note.stableID, note.localTasks ? 1 : 0, rowID,
                ])
            state.report.updated += 1
        } else {
            let identity = try newIdentity(for: note, forced: write.forceUID, db: db)
            uid = identity.uid
            if identity.reused { state.report.moved += 1 } else { state.report.added += 1 }
            try db.run(
                """
                INSERT INTO notes(uid, path, path_key, path_fold, name_key, title, mtime, size, hash, frontmatter,
                  stable_id, local_tasks) VALUES (?,?,?,?,?,?,?,?,?,?,?,?)
                """,
                [
                    uid, note.path, pathKey, Keys.fold(path: note.path), nameKey, note.title, note.mtime, note.size,
                    note.hash, note.frontmatterJSON, note.stableID, note.localTasks ? 1 : 0,
                ])
            rowID = db.lastInsertedRowID
        }
        state.affectedKeys.insert(nameKey)
        try insertText(of: note, rowID: rowID, db: db)
        try replaceChunks(note.chunks, noteID: rowID, db: db)

        for alias in note.aliases {
            let key = VaultPath.folded(alias)
            try db.run("INSERT INTO aliases(note_id, alias, key) VALUES (?,?,?)", [rowID, alias, key])
            state.affectedKeys.insert(key)
            state.affectedKeys.insert(Keys.name(of: alias))
        }
        for (ordinal, heading) in note.headings.enumerated() {
            try db.run(
                "INSERT INTO headings(note_id, ordinal, level, text, line) VALUES (?,?,?,?,?)",
                [rowID, ordinal, heading.level, heading.text, heading.line])
        }
        for tag in note.tags {
            try db.run(
                "INSERT INTO tags(note_id, tag, name, line) VALUES (?,?,?,?)", [rowID, tag.key, tag.name, tag.line])
        }
        try insertBadges(note.badges, noteID: rowID, db: db)
        for (ordinal, link) in note.links.enumerated() {
            let keys = LinkTarget.keys(link, fromPath: note.path)
            try db.run(
                """
                INSERT INTO links(from_note, ordinal, kind, to_note, target_raw, target_key, name_key, heading,
                  block_id, line) VALUES (?,?,?,?,?,?,?,?,?,?)
                """,
                [
                    rowID, ordinal, link.kind.rawValue, link.pointsToNote, link.target, keys.target, keys.name,
                    link.heading, link.blockID, link.line,
                ])
            state.newLinkIDs.append(db.lastInsertedRowID)
        }
        try writeTasks(
            note, target: TaskTarget(rowID: rowID, uid: uid, hints: write.hints, now: now), db: db, state: &state)

        try db.run("DELETE FROM issues WHERE path_key = ? AND mtime IS NOT NULL", [pathKey])
        if let problem = note.frontmatterProblem {
            try db.run(
                "INSERT INTO issues(path_key, path, kind, message, mtime, size) VALUES (?,?,?,?,?,?)",
                [pathKey, note.path, IndexIssue.Kind.invalidFrontmatter.rawValue, problem, note.mtime, note.size])
        }
    }

    /// The identity of a note that is new in the index: the one the app passed, the one of a removed note with
    /// the same content (a move seen as a removal and a creation), or a new one.
    private static func newIdentity(
        for note: ParsedNote, forced: String?, db: Database
    ) throws -> (uid: String, reused: Bool) {
        if let forced, try Int.fetchOne(db, sql: "SELECT 1 FROM notes WHERE uid = ?", arguments: [forced]) == nil {
            try db.run("DELETE FROM removed_notes WHERE uid = ?", [forced])
            return (forced, true)
        }
        let removed = try String.fetchOne(
            db, sql: "SELECT uid FROM removed_notes WHERE hash = ? ORDER BY removed_at LIMIT 1", arguments: [note.hash])
        if let uid = removed {
            try db.run("DELETE FROM removed_notes WHERE uid = ?", [uid])
            if try Int.fetchOne(db, sql: "SELECT 1 FROM notes WHERE uid = ?", arguments: [uid]) == nil {
                return (uid, true)
            }
        }
        return (UUID().uuidString.lowercased(), false)
    }

    private static func removeAliases(rowID: Int64, db: Database, state: inout WriteState) throws {
        for alias in try String.fetchAll(db, sql: "SELECT alias FROM aliases WHERE note_id = ?", arguments: [rowID]) {
            state.affectedKeys.insert(VaultPath.folded(alias))
            state.affectedKeys.insert(Keys.name(of: alias))
        }
        try db.run("DELETE FROM aliases WHERE note_id = ?", [rowID])
    }

    /// Removes a note. Its identity and the ids of its tasks are kept for a while (`removed_notes`,
    /// `orphan_tasks`), so that a move that arrives as a removal followed by a creation keeps them.
    static func removeNote(rowID: Int64, db: Database, now: Double, state: inout WriteState) throws {
        let sql = "SELECT uid, hash, path_key, name_key FROM notes WHERE id = ?"
        guard let row = try Row.fetchOne(db, sql: sql, arguments: [rowID]) else { return }
        state.affectedKeys.insert(row["name_key"])
        try removeAliases(rowID: rowID, db: db, state: &state)
        for task in try storedTasks(rowID: rowID, db: db) where !task.id.contains("^") {
            try db.run(
                "INSERT OR REPLACE INTO orphan_tasks(task_id, key, removed_at) VALUES (?,?,?)",
                [task.id, task.columns.keyDigest, now])
        }
        try db.run(
            "INSERT OR REPLACE INTO removed_notes(uid, hash, removed_at) VALUES (?,?,?)",
            [row["uid"] as String, row["hash"] as String, now])
        try db.run("DELETE FROM notes_fts WHERE rowid = ?", [rowID])
        try db.run("DELETE FROM issues WHERE path_key = ? AND mtime IS NOT NULL", [row["path_key"] as String])
        try db.run("DELETE FROM notes WHERE id = ?", [rowID])
    }

    // MARK: Tasks

    private static func storedTasks(rowID: Int64, db: Database) throws -> [StoredTask] {
        try Row.fetchAll(
            db,
            sql: """
                SELECT task_id, line, status, text, due, priority, recurrence, done_date, tags, block_id
                FROM tasks WHERE note_id = ? ORDER BY line, ordinal
                """, arguments: [rowID]
        ).map { row in
            let tagsJSON: String = row["tags"]
            let tags = (try? JSONDecoder().decode([String].self, from: Data(tagsJSON.utf8))) ?? []
            return StoredTask(
                id: row["task_id"],
                columns: TaskColumns(
                    status: row["status"], text: row["text"], due: row["due"], priority: row["priority"],
                    recurrence: row["recurrence"], doneDate: row["done_date"], tags: tags, blockID: row["block_id"]),
                line: row["line"])
        }
    }

    /// The note a set of tasks is written for.
    private struct TaskTarget {
        var rowID: Int64
        var uid: String
        var hints: [Int: String]
        var now: Double
    }

    private static func writeTasks(
        _ note: ParsedNote, target: TaskTarget, db: Database, state: inout WriteState
    ) throws {
        let (rowID, uid, hints, now) = (target.rowID, target.uid, target.hints, target.now)
        let old = try storedTasks(rowID: rowID, db: db)
        let columns = note.tasks.map { TaskColumns($0.item) }
        let lines = note.tasks.map { $0.item.lineNumber }
        var acceptable = Set<String>()
        for id in hints.values where !id.contains("^") {
            if try Int.fetchOne(db, sql: "SELECT 1 FROM orphan_tasks WHERE task_id = ?", arguments: [id]) != nil {
                acceptable.insert(id)
            }
        }
        // An id that another note still owns cannot be given away yet: its source has not been processed. It is
        // kept and claimed at the end of the run, when the source has released it (or never, when it keeps it).
        let owned = Set(old.map(\.id))
        for (line, id) in hints where !id.contains("^") && !owned.contains(id) && !acceptable.contains(id) {
            let target = zip(lines, columns).first { $0.0 == line }?.1
            if let target, try Int.fetchOne(db, sql: "SELECT 1 FROM tasks WHERE task_id = ?", arguments: [id]) != nil {
                try db.run(
                    "INSERT INTO pending_hints(note_id, line, key, task_id, created_at) VALUES (?,?,?,?,?)",
                    [rowID, line, target.keyDigest, id, now])
            }
        }
        let assigned = TaskIdentityMatcher.assign(
            noteID: uid, old: old, new: columns, lines: lines, hints: hints, acceptableHints: acceptable)
        let kept = Set(assigned.compactMap { $0 })
        // A task that was written provisionally and is rewritten now: its candidate key must be its current one.
        for (ordinal, id) in assigned.enumerated() where owned.contains(id ?? "") {
            try db.run("UPDATE pending_tasks SET key = ? WHERE task_id = ?", [columns[ordinal].keyDigest, id])
        }
        for task in old where !task.id.contains("^") && !kept.contains(task.id) {
            try db.run(
                "INSERT OR REPLACE INTO orphan_tasks(task_id, key, removed_at) VALUES (?,?,?)",
                [task.id, task.columns.keyDigest, now])
        }
        try db.run("DELETE FROM tasks WHERE note_id = ?", [rowID])
        let encoder = JSONEncoder()
        for (ordinal, task) in note.tasks.enumerated() {
            let column = columns[ordinal]
            let id: String
            if let assignedID = assigned[ordinal] {
                id = assignedID
                if acceptable.contains(id) { try db.run("DELETE FROM orphan_tasks WHERE task_id = ?", [id]) }
            } else {
                id = UUID().uuidString.lowercased()
                try db.run("INSERT INTO pending_tasks(task_id, key) VALUES (?, ?)", [id, column.keyDigest])
            }
            let tags = (try? encoder.encode(column.tags)).flatMap { String(bytes: $0, encoding: .utf8) } ?? "[]"
            try db.run(
                """
                INSERT INTO tasks(task_id, note_id, ordinal, line, status, text, due, has_time, priority, recurrence,
                  done_date, tags, block_id, source, parent_line, subtask_count, done_subtask_count, needs_context)
                VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)
                """,
                [
                    id, rowID, ordinal, task.item.lineNumber, column.status, column.text, column.due, column.hasTime,
                    column.priority, column.recurrence, column.doneDate, tags, column.blockID, task.item.source,
                    task.parentLine, task.subtaskCount, task.completedSubtaskCount,
                    task.needsContext,
                ])
        }
        // An orphaned id that a task of this note took back (same note, moved line) is not an orphan any more.
        if !old.isEmpty {
            for id in kept { try db.run("DELETE FROM orphan_tasks WHERE task_id = ?", [id]) }
        }
    }

    /// Gives tasks that got a new id the id of an orphaned task with the same text and tokens: a task cut from one
    /// note and pasted into another (docs/07). The candidates (`pending_tasks`) are written together with the tasks,
    /// so a run that was cancelled between batches still reconciles them at the end of the next one.
    static func reconcileTasks(db: Database, now: Double) throws {
        try claimHints(db: db, now: now)
        let pending = try Row.fetchAll(db, sql: "SELECT seq, task_id, key FROM pending_tasks ORDER BY seq")
        guard !pending.isEmpty else { return }
        let hasOrphans = (try Int.fetchOne(db, sql: "SELECT count(*) FROM orphan_tasks") ?? 0) > 0
        for task in pending where hasOrphans {
            let freshID: String = task["task_id"]
            // The task may be gone or rewritten since (the note changed again).
            guard try Int.fetchOne(db, sql: "SELECT 1 FROM tasks WHERE task_id = ?", arguments: [freshID]) != nil,
                let orphan = try Row.fetchOne(
                    db, sql: "SELECT seq, task_id FROM orphan_tasks WHERE key = ? ORDER BY seq LIMIT 1",
                    arguments: [task["key"] as String])
            else { continue }
            let oldID: String = orphan["task_id"]
            try db.run("DELETE FROM orphan_tasks WHERE seq = ?", [orphan["seq"] as Int64])
            guard try Int.fetchOne(db, sql: "SELECT 1 FROM tasks WHERE task_id = ?", arguments: [oldID]) == nil
            else { continue }
            try db.run("UPDATE tasks SET task_id = ? WHERE task_id = ?", [oldID, freshID])
        }
        try db.run("DELETE FROM pending_tasks")
    }

    /// Gives the task on the hinted line the id the app passed, when the id has become free (the source note
    /// released it, so it is an orphan). An id that is still owned by a task stays hinted until it is released.
    /// Explicit ids beat the guess by text, so this runs before the reconciliation of the other candidates.
    private static func claimHints(db: Database, now: Double) throws {
        var claimed = Set<String>()
        let hints = try Row.fetchAll(db, sql: "SELECT seq, note_id, line, key, task_id FROM pending_hints ORDER BY seq")
        for hint in hints {
            let id: String = hint["task_id"]
            let seq: Int64 = hint["seq"]
            if try Int.fetchOne(db, sql: "SELECT 1 FROM tasks WHERE task_id = ?", arguments: [id]) != nil { continue }
            defer { try? db.run("DELETE FROM pending_hints WHERE seq = ?", [seq]) }
            guard try Int.fetchOne(db, sql: "SELECT 1 FROM orphan_tasks WHERE task_id = ?", arguments: [id]) != nil
            else { continue }
            // The hint belongs to the task it was given for (its text and tokens), wherever it is now: lines shift
            // when the note is edited again. When that task is gone or was edited, the hint is dropped.
            let hintedLine: Int = hint["line"]
            let hintedKey: String = hint["key"]
            let candidates = try storedTasks(rowID: hint["note_id"], db: db).filter {
                $0.columns.keyDigest == hintedKey && !$0.id.contains("^") && !claimed.contains($0.id)
            }
            guard let target = candidates.min(by: { abs($0.line - hintedLine) < abs($1.line - hintedLine) }) else {
                continue
            }
            let current = target.id
            claimed.insert(id)
            try db.run("UPDATE tasks SET task_id = ? WHERE task_id = ?", [id, current])
            try db.run("DELETE FROM orphan_tasks WHERE task_id = ?", [id])
            try db.run("DELETE FROM pending_tasks WHERE task_id = ?", [current])
        }
    }

    /// Forgets identities that were not claimed for `lifetime` seconds.
    static func purge(db: Database, olderThan cutoff: Double) throws {
        try db.run("DELETE FROM orphan_tasks WHERE removed_at < ?", [cutoff])
        try db.run("DELETE FROM removed_notes WHERE removed_at < ?", [cutoff])
        try db.run("DELETE FROM pending_hints WHERE created_at < ?", [cutoff])
    }

    // MARK: Attachments and issues

    static func upsertAttachment(
        path: String, size: Int, mtime: Double, text: String? = nil, db: Database, state: inout WriteState
    ) throws {
        let name = VaultPath.name(of: path)
        let key = Keys.fileName(of: path)
        // The file changed: the text found in the old one is stale.
        try removeAttachmentText(pathKey: Keys.path(path), db: db)
        try db.run(
            """
            INSERT OR REPLACE INTO attachments(path, path_key, path_fold, name, name_key, size, mtime, hash, kind)
            VALUES (?,?,?,?,?,?,?,NULL,?)
            """,
            [path, Keys.path(path), VaultPath.folded(path), name, key, size, mtime, Keys.attachmentKind(path)])
        // The text of a data file (JSON, YAML, XML, HTML) is read together with the file: no note has to use it.
        if let text {
            try storeAttachmentText(
                pathKey: Keys.path(path), version: (mtime, size), found: ExtractedText(source: "text", text: text),
                db: db)
        }
        state.affectedKeys.insert(key)
        state.report.attachmentsChanged += 1
    }

    static func removeAttachment(pathKey: String, db: Database, state: inout WriteState) throws {
        let sql = "SELECT name_key FROM attachments WHERE path_key = ?"
        guard let name = try String.fetchOne(db, sql: sql, arguments: [pathKey]) else { return }
        state.affectedKeys.insert(name)
        try removeAttachmentText(pathKey: pathKey, db: db)
        try db.run("DELETE FROM attachments WHERE path_key = ?", [pathKey])
        state.report.attachmentsChanged += 1
    }

    /// Replaces the issues the folder walk reported for a region (a subtree or one path).
    static func replaceTreeIssues(db: Database, region: Region, issues: [IndexIssue]) throws {
        let (clause, arguments) = region.sqlCondition(column: "path_key")
        try db.run(
            "DELETE FROM issues WHERE mtime IS NULL AND \(clause)", arguments)
        for issue in issues {
            try db.run(
                "INSERT OR REPLACE INTO issues(path_key, path, kind, message, mtime, size) VALUES (?,?,?,?,NULL,NULL)",
                [Keys.path(issue.path), issue.path, issue.kind.rawValue, issue.message])
        }
    }

    // MARK: Links

    /// Resolves the links of the notes written in this transaction and the links whose candidates changed.
    static func resolveLinks(db: Database, state: inout WriteState) throws {
        let resolver = LinkResolver(db: db)
        var done = Set<Int64>()
        let select = """
            SELECT l.id, l.from_note, n.path, l.kind, l.to_note, l.target_raw, l.target_key, l.name_key,
              l.target_note, l.target_attachment, l.ambiguous
            FROM links l JOIN notes n ON n.id = l.from_note
            """
        func process(_ rows: [Row]) throws {
            for row in rows {
                let id: Int64 = row["id"]
                guard done.insert(id).inserted else { continue }
                let link = LinkResolver.LinkRow(
                    id: id, fromNote: row["from_note"], fromPath: row["path"],
                    kind: IndexedLinkKind(rawValue: row["kind"]) ?? .wikilink, toNote: row["to_note"],
                    raw: row["target_raw"], targetKey: row["target_key"], nameKey: row["name_key"])
                let resolved = try resolver.resolve(link)
                let current = ResolvedLink(
                    note: row["target_note"], attachment: row["target_attachment"],
                    ambiguous: (row["ambiguous"] as Int) != 0)
                if resolved != current {
                    try db.run(
                        "UPDATE links SET target_note = ?, target_attachment = ?, ambiguous = ? WHERE id = ?",
                        [resolved.note, resolved.attachment, resolved.ambiguous, id])
                }
            }
        }
        for chunk in state.newLinkIDs.chunked(into: 400) {
            let marks = Array(repeating: "?", count: chunk.count).joined(separator: ",")
            try process(
                Row.fetchAll(db, sql: select + " WHERE l.id IN (\(marks))", arguments: StatementArguments(chunk)))
        }
        for chunk in Array(state.affectedKeys).chunked(into: 400) {
            let marks = Array(repeating: "?", count: chunk.count).joined(separator: ",")
            try process(
                Row.fetchAll(db, sql: select + " WHERE l.name_key IN (\(marks))", arguments: StatementArguments(chunk)))
        }
        state.newLinkIDs = []
        state.affectedKeys = []
    }
}

extension Array {
    func chunked(into size: Int) -> [[Element]] {
        stride(from: 0, to: count, by: size).map { Array(self[$0..<Swift.min($0 + size, count)]) }
    }
}

/// A part of the vault to compare with the index.
struct Region: Sendable, Hashable {
    var path: String
    /// True for a folder and everything in it (`""` is the whole vault); false for one file.
    var subtree: Bool

    /// The whole vault: `""`, and also `/` (leading, trailing and repeated `/` mean nothing in a vault path).
    var isRoot: Bool { subtree && VaultPath.components(path).isEmpty }

    /// SQL that selects the rows of `column` (a path key) in the region.
    func sqlCondition(column: String) -> (String, StatementArguments) {
        if isRoot { return ("1 = 1", StatementArguments()) }
        let key = Keys.path(VaultPath.components(path).joined(separator: "/"))
        if !subtree { return ("\(column) = ?", [key]) }
        return ("(\(column) = ? OR (\(column) >= ? AND \(column) < ?))", [key, key + "/", key + "0"])
    }

    func contains(_ other: String) -> Bool {
        isRoot || (subtree ? VaultPath.isDescendant(other, of: path) : Keys.path(other) == Keys.path(path))
    }
}
