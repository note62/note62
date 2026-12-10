import Foundation
import GRDB

/// Minimal slice of IndexKit: `notes`, `headings` and `notes_fts` (FTS5, unicode61 remove_diacritics 2).
final class VaultIndex: Sendable {
    let db: DatabasePool
    let root: URL

    init(root: URL, dbPath: String) throws {
        self.root = root
        for suffix in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: dbPath + suffix) }
        db = try DatabasePool(path: dbPath)
        try db.write { db in
            try db.execute(sql: """
                CREATE TABLE notes(
                  id INTEGER PRIMARY KEY, path TEXT NOT NULL UNIQUE, title TEXT NOT NULL,
                  mtime REAL NOT NULL, size INTEGER NOT NULL);
                CREATE TABLE headings(note_id INTEGER NOT NULL, level INTEGER NOT NULL, text TEXT NOT NULL, line INTEGER NOT NULL);
                CREATE INDEX headings_note ON headings(note_id);
                CREATE VIRTUAL TABLE notes_fts USING fts5(title, body, tokenize = 'unicode61 remove_diacritics 2');
                """)
        }
    }

    /// FTS5 and the tokenizer: ask SQLite directly instead of assuming.
    func selfCheck() throws -> String {
        try db.read { db in
            let version = try String.fetchOne(db, sql: "SELECT sqlite_version()") ?? "?"
            let opts = try String.fetchAll(db, sql: "PRAGMA compile_options").filter { $0.contains("FTS") }
            return "SQLite \(version), \(opts.joined(separator: ","))"
        }
    }

    static func relativePath(_ url: URL, root: URL) -> String {
        String(url.standardizedFileURL.path.dropFirst(root.standardizedFileURL.path.count + 1))
    }

    struct Parsed {
        var title: String
        var body: String
        var headings: [(level: Int, text: String, line: Int)]
    }

    static func parse(_ text: String, fallbackTitle: String) -> Parsed {
        var headings: [(level: Int, text: String, line: Int)] = []
        // `\r\n` is a single Character in Swift, so splitting on "\n" would not work for CRLF files.
        // Normalise line endings (and drop a BOM) first; line numbers stay the same.
        var text = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        if text.hasPrefix("\u{FEFF}") { text.removeFirst() }
        var fence: (char: Character, length: Int)? = nil  // open fenced code block (CommonMark)
        var inFrontmatter = false
        var line = 0
        for raw in text.split(separator: "\n", omittingEmptySubsequences: false) {
            line += 1
            if line == 1 && raw == "---" { inFrontmatter = true; continue }
            if inFrontmatter { if raw == "---" { inFrontmatter = false }; continue }
            // Fences: up to 3 spaces of indent, 3+ backticks or tildes. The closing fence must use the same
            // character, be at least as long as the opening one and have nothing but spaces after it.
            let stripped = raw.drop(while: { $0 == " " })
            if raw.count - stripped.count <= 3, let c = stripped.first, c == "`" || c == "~" {
                let run = stripped.prefix(while: { $0 == c }).count
                if run >= 3 {
                    let rest = stripped.dropFirst(run)
                    if let open = fence {
                        if c == open.char, run >= open.length, rest.allSatisfy({ $0 == " " || $0 == "\t" }) { fence = nil }
                        continue
                    } else if c == "~" || !rest.contains("`") {
                        fence = (c, run)
                        continue
                    }
                }
            }
            if fence != nil { continue }
            if raw.hasPrefix("#") {
                let level = raw.prefix(while: { $0 == "#" }).count
                if level <= 6, raw.dropFirst(level).hasPrefix(" ") {
                    headings.append((level, raw.dropFirst(level).trimmingCharacters(in: .whitespaces), line))
                }
            }
        }
        let title = headings.first(where: { $0.level == 1 })?.text ?? fallbackTitle
        return Parsed(title: title, body: text, headings: headings)
    }

    /// Reads a note if (and only if) the path is currently indexable: a regular file (symbolic links and
    /// directories are not followed; `attributesOfItem` uses lstat) that is readable UTF-8.
    private static func load(_ fileURL: URL) -> (mtime: Double, size: Int, parsed: Parsed)? {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: fileURL.path),
            (attrs[.type] as? FileAttributeType) == .typeRegular,
            let text = try? String(contentsOf: fileURL, encoding: .utf8)
        else { return nil }
        let mtime = (attrs[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        let size = (attrs[.size] as? Int) ?? 0
        return (mtime, size, parse(text, fallbackTitle: fileURL.deletingPathExtension().lastPathComponent))
    }

    /// Indexes the file, or drops its record when it is no longer indexable (deleted, replaced by a symlink
    /// or directory, unreadable, not UTF-8). The index must never keep content of a path that cannot be read.
    func upsert(fileURL: URL, in db: Database) throws {
        let rel = Self.relativePath(fileURL, root: root)
        guard let (mtime, size, parsed) = Self.load(fileURL) else {
            try remove(relativePath: rel, in: db)
            return
        }
        try remove(relativePath: rel, in: db)
        try db.execute(sql: "INSERT INTO notes(path, title, mtime, size) VALUES (?,?,?,?)",
                       arguments: [rel, parsed.title, mtime, size])
        let id = db.lastInsertedRowID
        try db.execute(sql: "INSERT INTO notes_fts(rowid, title, body) VALUES (?,?,?)",
                       arguments: [id, parsed.title, parsed.body])
        for h in parsed.headings {
            try db.execute(sql: "INSERT INTO headings(note_id, level, text, line) VALUES (?,?,?,?)",
                           arguments: [id, h.level, h.text, h.line])
        }
    }

    /// Removes a note and, if `rel` was a directory, everything indexed below it.
    func removeTree(path: String) throws {
        let prefix = Self.relativePath(URL(fileURLWithPath: path), root: root) + "/"
        try db.write { db in
            let ids = try Int64.fetchAll(
                db, sql: "SELECT id FROM notes WHERE substr(path, 1, ?) = ?", arguments: [prefix.count, prefix])
            for id in ids {
                try db.execute(sql: "DELETE FROM notes_fts WHERE rowid = ?", arguments: [id])
                try db.execute(sql: "DELETE FROM headings WHERE note_id = ?", arguments: [id])
                try db.execute(sql: "DELETE FROM notes WHERE id = ?", arguments: [id])
            }
        }
    }

    func remove(relativePath rel: String, in db: Database) throws {
        guard let id = try Int64.fetchOne(db, sql: "SELECT id FROM notes WHERE path = ?", arguments: [rel]) else { return }
        try db.execute(sql: "DELETE FROM notes_fts WHERE rowid = ?", arguments: [id])
        try db.execute(sql: "DELETE FROM headings WHERE note_id = ?", arguments: [id])
        try db.execute(sql: "DELETE FROM notes WHERE id = ?", arguments: [id])
    }

    /// Full scan. Returns the number of indexed notes.
    func indexAll() throws -> Int {
        var files: [URL] = []
        if let e = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) {
            for case let url as URL in e where url.pathExtension == "md" { files.append(url) }
        }
        for start in stride(from: 0, to: files.count, by: 500) {
            try db.write { db in
                for url in files[start..<min(start + 500, files.count)] { try upsert(fileURL: url, in: db) }
            }
        }
        return files.count
    }

    /// Re-checks many paths in one transaction (a burst of events must not cost one commit per file).
    func reindex(paths: [String]) throws {
        try db.write { db in
            for path in paths where path.hasSuffix(".md") {
                try upsert(fileURL: URL(fileURLWithPath: path), in: db)
            }
        }
    }

    /// Compares the whole vault with the index: adds missing notes, removes vanished ones and re-indexes
    /// notes whose mtime or size changed. Used after a watcher overflow (lost events).
    /// Limit: an edit that keeps both size and mtime (to 1 ms) is not noticed.
    @discardableResult
    func fullSync() throws -> (added: Int, removed: Int, updated: Int) {
        var onDisk: [String: (mtime: Double, size: Int, url: URL)] = [:]
        if let e = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) {
            for case let url as URL in e where url.pathExtension == "md" {
                guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
                    (attrs[.type] as? FileAttributeType) == .typeRegular
                else { continue }
                onDisk[Self.relativePath(url, root: root)] = (
                    (attrs[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0, (attrs[.size] as? Int) ?? 0, url
                )
            }
        }
        let indexed: [String: (mtime: Double, size: Int)] = try db.read { db in
            var m: [String: (mtime: Double, size: Int)] = [:]
            for row in try Row.fetchAll(db, sql: "SELECT path, mtime, size FROM notes") { m[row["path"]] = (row["mtime"], row["size"]) }
            return m
        }
        let gone = indexed.keys.filter { onDisk[$0] == nil }
        var todo: [URL] = []
        var added = 0, updated = 0
        for (rel, d) in onDisk {
            if let i = indexed[rel] {
                if abs(i.mtime - d.mtime) > 0.001 || i.size != d.size { todo.append(d.url); updated += 1 }
            } else {
                todo.append(d.url); added += 1
            }
        }
        try db.write { db in for rel in gone { try remove(relativePath: rel, in: db) } }
        for start in stride(from: 0, to: todo.count, by: 500) {
            try db.write { db in
                for url in todo[start..<min(start + 500, todo.count)] { try upsert(fileURL: url, in: db) }
            }
        }
        return (added, gone.count, updated)
    }

    func reindex(path: String) throws {
        let url = URL(fileURLWithPath: path)
        guard url.pathExtension == "md" else { return }
        try db.write { db in
            try upsert(fileURL: url, in: db)
        }
    }

    struct Hit: Codable, Sendable {
        var path: String
        var title: String
        var snippet: String
    }

    func search(_ query: String, limit: Int = 20) throws -> [Hit] {
        // Quote each token so user input cannot break FTS5 syntax; prefix match on the last one.
        let tokens = query.split(whereSeparator: { $0.isWhitespace })
            .map { "\"" + $0.replacingOccurrences(of: "\"", with: "") + "\"" }
        guard let last = tokens.last else { return [] }
        let match = (tokens.dropLast() + [last + "*"]).joined(separator: " ")
        return try db.read { db in
            try Row.fetchAll(db, sql: """
                SELECT n.path, n.title, snippet(notes_fts, 1, '[', ']', '…', 12) AS snip
                FROM notes_fts JOIN notes n ON n.id = notes_fts.rowid
                WHERE notes_fts MATCH ? ORDER BY rank LIMIT ?
                """, arguments: [match, limit]).map {
                Hit(path: $0["path"], title: $0["title"], snippet: $0["snip"])
            }
        }
    }

    func count() throws -> Int { try db.read { try Int.fetchOne($0, sql: "SELECT count(*) FROM notes") ?? 0 } }
}
