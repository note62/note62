import Foundation
import GRDB

/// The schema of the index. It is a cache: a database with a schema this build does not know (written by a newer
/// build), with other contents than `contentVersion` describes, or a damaged one is deleted and rebuilt from the
/// files (docs/01, "co se smí mazat"). Migrations only exist for the future: while the index is cheap to rebuild,
/// bumping `contentVersion` is the way to change what is stored.
enum Schema {
    /// Changes whenever the way notes are parsed or stored changes in a way that old rows would not match a fresh
    /// index. A different value rebuilds the index.
    static let contentVersion = 14
    static let formatName = "note62-index"

    static func migrator() -> DatabaseMigrator {
        var migrator = DatabaseMigrator()
        migrator.registerMigration("v1") { db in
            try db.execute(sql: v1)
        }
        migrator.registerMigration("v2") { db in
            try db.execute(sql: v2)
        }
        migrator.registerMigration("v3") { db in
            try db.execute(sql: v3)
        }
        migrator.registerMigration("v4") { db in
            try db.execute(sql: v4)
            try countStoredWords(db: db)
        }
        migrator.registerMigration("v5") { db in
            try db.execute(sql: v5)
        }
        migrator.registerMigration("v6") { db in
            try db.execute(sql: v6)
        }
        migrator.registerMigration("v7") { db in
            try db.execute(sql: v7)
        }
        migrator.registerMigration("v8") { db in
            try rewriteStoredText(db: db, where: UnspacedText.contains)
        }
        migrator.registerMigration("v9") { db in
            try rewriteStoredText(db: db) { DotlessI.isIn($0) || UnspacedText.containsHangul($0) }
        }
        return migrator
    }

    /// Texts without spaces between words are stored with separators (`UnspacedText`, #1518), since `v9` also Korean, and
    /// the Turkish `ı` in a form that is found as `i` (`DotlessI`, #1571). A migration and not a new content version, so
    /// that the identities, the vectors and the text of the attachments stay. The attachments are not read again, so
    /// their stored text is rewritten here; the notes are read again once by the next run of the indexer (the same mark
    /// as for the chunks of `v2`), in batches and only when there is such a text among them.
    ///
    /// - Parameter affected: whether a stored text has something that is stored in another way now.
    private static func rewriteStoredText(db: Database, where affected: (String) -> Bool) throws {
        let attachments = try Int64.fetchAll(db, sql: "SELECT rowid FROM attachment_fts")
        for id in attachments {
            let sql = "SELECT text FROM attachment_fts WHERE rowid = ?"
            guard let text = try String.fetchOne(db, sql: sql, arguments: [id]), affected(text) else { continue }
            let stored = IndexText.stored(IndexText.original(text))
            // Compared by bytes: `==` compares characters.
            guard !stored.utf8.elementsEqual(text.utf8) else { continue }
            try db.execute(sql: "UPDATE attachment_fts SET text = ? WHERE rowid = ?", arguments: [stored, id])
        }
        let notes = try Row.fetchCursor(db, sql: "SELECT title, body FROM notes_fts")
        while let row = try notes.next() {
            let title: String = row["title"]
            guard affected(title.precomposedStringWithCanonicalMapping) || affected(row["body"]) else { continue }
            try db.execute(sql: "INSERT OR REPLACE INTO meta(key, value) VALUES ('chunksPending', '1')")
            return
        }
    }

    /// The badges of the notes (docs/03). The notes of an existing index are read again once (the same mark as for
    /// the chunks of `v2`), which keeps their identities.
    private static let v7 = """
        CREATE TABLE badges(
          note_id INTEGER NOT NULL REFERENCES notes(id) ON DELETE CASCADE,
          text TEXT NOT NULL,
          color TEXT NOT NULL
        );
        CREATE INDEX badges_note ON badges(note_id);
        INSERT OR REPLACE INTO meta(key, value) SELECT 'chunksPending', '1' WHERE EXISTS (SELECT 1 FROM notes);
        """

    /// The shared stable ID of a note as the key was first named (`note62-id`). Its rows came from a content version
    /// that is rebuilt now, so nothing is read again here.
    private static let v5 = """
        ALTER TABLE notes ADD COLUMN note62_id TEXT;
        CREATE INDEX notes_note62_id ON notes(note62_id, path_key);
        """

    /// The shared stable ID of a note (`id`, any text, docs/01 and docs/02). Not unique: copies of a file have the same
    /// one, and ``VaultIndex/note(stableID:)`` picks one by the path. The content version that came with it rebuilds
    /// the rows.
    private static let v6 = """
        DROP INDEX notes_note62_id;
        ALTER TABLE notes RENAME COLUMN note62_id TO stable_id;
        CREATE INDEX notes_stable_id ON notes(stable_id, path_key);
        """

    /// Semantic search and the text of attachments (docs/17). Added as a migration, not as a new content version,
    /// so that an existing index keeps the identities of its notes and tasks; the new tables are filled by the next
    /// run of the indexer and of the background work.
    private static let v2 = """
        -- The parts of a note that are embedded. The text is kept for the embedding job and for the snippet.
        CREATE TABLE chunks(
          id INTEGER PRIMARY KEY,
          note_id INTEGER NOT NULL REFERENCES notes(id) ON DELETE CASCADE,
          ordinal INTEGER NOT NULL,
          line INTEGER NOT NULL,
          heading TEXT,
          text TEXT NOT NULL,
          text_hash TEXT NOT NULL
        );
        CREATE INDEX chunks_note ON chunks(note_id);

        -- One vector per chunk (4 bytes of scale and one Int8 per component, see VectorMath) of the model named in
        -- `meta.embeddingModel`. A chunk without a row here is waiting for the background job.
        CREATE TABLE chunk_vectors(
          chunk_id INTEGER PRIMARY KEY REFERENCES chunks(id) ON DELETE CASCADE,
          vector BLOB NOT NULL
        );

        -- The text recognized in an image or read from the text layer of a PDF. `path_key` is the key of the file in
        -- `attachments`; a row exists once the file was looked at (also when it has no text).
        CREATE TABLE attachment_text(
          id INTEGER PRIMARY KEY,
          path_key TEXT NOT NULL UNIQUE,
          mtime REAL NOT NULL,
          size INTEGER NOT NULL,
          source TEXT NOT NULL,
          text TEXT NOT NULL
        );
        CREATE VIRTUAL TABLE attachment_fts USING fts5(text, tokenize = 'unicode61 remove_diacritics 2');

        -- Which files notes use: reading only used attachments and forgetting the text of unused ones look at it.
        CREATE INDEX links_attachment ON links(target_attachment);

        -- The notes of an index made before this migration have no chunks: the next run of the indexer reads them
        -- again (whatever their mtime says) and removes this mark. A new database has no notes and gets no mark.
        INSERT OR REPLACE INTO meta(key, value) SELECT 'chunksPending', '1' WHERE EXISTS (SELECT 1 FROM notes);
        """

    /// Chunks the embedder refused, so that they leave the backlog of the background work and are not tried at every
    /// run (#566). The mark goes with the chunk (the note changed) and with the vectors of a model that is replaced.
    private static let v3 = """
        CREATE TABLE chunk_failures(
          chunk_id INTEGER PRIMARY KEY REFERENCES chunks(id) ON DELETE CASCADE
        );
        """

    /// The words read from an attachment (statistics in Settings › Attachments, #908), so that they are not counted
    /// from the text at every look. Rows made before get the count from their stored text, the same way new ones do
    /// (``ExtractedText/wordCount(of:)``); it runs once, in the migration.
    private static let v4 = """
        ALTER TABLE attachment_text ADD COLUMN words INTEGER NOT NULL DEFAULT 0;
        """

    /// Counts the words of the attachments read before the column `words` existed.
    private static func countStoredWords(db: Database) throws {
        let rows = try Row.fetchAll(
            db,
            sql: """
                SELECT t.id AS id, f.text AS text FROM attachment_text t JOIN attachment_fts f ON f.rowid = t.id
                WHERE t.source != 'text'
                """)
        for row in rows {
            let words = ExtractedText.wordCount(of: row["text"] as String)
            let id: Int64 = row["id"]
            try db.execute(sql: "UPDATE attachment_text SET words = ? WHERE id = ?", arguments: [words, id])
        }
    }

    private static let v1 = """
        CREATE TABLE meta(key TEXT PRIMARY KEY, value TEXT NOT NULL) WITHOUT ROWID;

        CREATE TABLE notes(
          id INTEGER PRIMARY KEY,
          uid TEXT NOT NULL UNIQUE,
          path TEXT NOT NULL,
          path_key TEXT NOT NULL UNIQUE,
          path_fold TEXT NOT NULL,
          name_key TEXT NOT NULL,
          title TEXT NOT NULL,
          mtime REAL NOT NULL,
          size INTEGER NOT NULL,
          hash TEXT NOT NULL,
          frontmatter TEXT,
          -- 1 for a note with `task_scope: local`: its tasks stay out of every overview (VaultIndex.overviewConditions).
          local_tasks INTEGER NOT NULL DEFAULT 0
        );
        CREATE INDEX notes_name ON notes(name_key);
        CREATE INDEX notes_hash ON notes(hash);

        CREATE TABLE aliases(
          note_id INTEGER NOT NULL REFERENCES notes(id) ON DELETE CASCADE,
          alias TEXT NOT NULL,
          key TEXT NOT NULL
        );
        CREATE INDEX aliases_note ON aliases(note_id);
        CREATE INDEX aliases_key ON aliases(key);

        CREATE VIRTUAL TABLE notes_fts USING fts5(title, body, tokenize = 'unicode61 remove_diacritics 2');

        CREATE TABLE headings(
          note_id INTEGER NOT NULL REFERENCES notes(id) ON DELETE CASCADE,
          ordinal INTEGER NOT NULL,
          level INTEGER NOT NULL,
          text TEXT NOT NULL,
          line INTEGER NOT NULL
        );
        CREATE INDEX headings_note ON headings(note_id);

        CREATE TABLE links(
          id INTEGER PRIMARY KEY,
          from_note INTEGER NOT NULL REFERENCES notes(id) ON DELETE CASCADE,
          ordinal INTEGER NOT NULL,
          kind TEXT NOT NULL,
          to_note INTEGER NOT NULL,
          target_raw TEXT NOT NULL,
          target_key TEXT NOT NULL,
          name_key TEXT NOT NULL,
          heading TEXT,
          block_id TEXT,
          line INTEGER NOT NULL,
          target_note INTEGER REFERENCES notes(id) ON DELETE SET NULL,
          target_attachment TEXT,
          ambiguous INTEGER NOT NULL DEFAULT 0
        );
        CREATE INDEX links_from ON links(from_note);
        CREATE INDEX links_target ON links(target_note);
        CREATE INDEX links_name ON links(name_key);

        CREATE TABLE tags(
          note_id INTEGER NOT NULL REFERENCES notes(id) ON DELETE CASCADE,
          tag TEXT NOT NULL,
          name TEXT NOT NULL,
          line INTEGER NOT NULL
        );
        CREATE INDEX tags_tag ON tags(tag);
        CREATE INDEX tags_note ON tags(note_id);

        CREATE TABLE tasks(
          id INTEGER PRIMARY KEY,
          task_id TEXT NOT NULL UNIQUE,
          note_id INTEGER NOT NULL REFERENCES notes(id) ON DELETE CASCADE,
          ordinal INTEGER NOT NULL,
          line INTEGER NOT NULL,
          status TEXT NOT NULL,
          text TEXT NOT NULL,
          due TEXT,
          has_time INTEGER NOT NULL,
          priority INTEGER,
          recurrence TEXT,
          done_date TEXT,
          tags TEXT NOT NULL,
          block_id TEXT,
          source TEXT NOT NULL,
          parent_line INTEGER,
          subtask_count INTEGER NOT NULL,
          done_subtask_count INTEGER NOT NULL,
          needs_context INTEGER NOT NULL DEFAULT 0
        );
        CREATE INDEX tasks_note ON tasks(note_id);
        CREATE INDEX tasks_status ON tasks(status);

        CREATE TABLE orphan_tasks(
          seq INTEGER PRIMARY KEY AUTOINCREMENT,
          task_id TEXT NOT NULL UNIQUE,
          key TEXT NOT NULL,
          removed_at REAL NOT NULL
        );
        CREATE INDEX orphan_tasks_key ON orphan_tasks(key);

        -- Tasks that got a new id and wait to be reconciled with an orphaned id at the end of a run. Kept in the
        -- database so that a run that is cancelled between batches does not lose the candidates.
        CREATE TABLE pending_tasks(
          seq INTEGER PRIMARY KEY AUTOINCREMENT,
          task_id TEXT NOT NULL UNIQUE,
          key TEXT NOT NULL
        );

        -- Task ids an app passed for a task that came from another note, which has not been processed yet (the id is
        -- still owned by a task there). Claimed at the end of the run, when the source has released the id.
        CREATE TABLE pending_hints(
          seq INTEGER PRIMARY KEY AUTOINCREMENT,
          note_id INTEGER NOT NULL REFERENCES notes(id) ON DELETE CASCADE,
          line INTEGER NOT NULL,
          key TEXT NOT NULL,
          task_id TEXT NOT NULL,
          created_at REAL NOT NULL
        );

        CREATE TABLE removed_notes(
          uid TEXT PRIMARY KEY,
          hash TEXT NOT NULL,
          removed_at REAL NOT NULL
        ) WITHOUT ROWID;
        CREATE INDEX removed_notes_hash ON removed_notes(hash);

        CREATE TABLE attachments(
          path TEXT NOT NULL,
          path_key TEXT NOT NULL PRIMARY KEY,
          path_fold TEXT NOT NULL,
          name TEXT NOT NULL,
          name_key TEXT NOT NULL,
          size INTEGER NOT NULL,
          mtime REAL NOT NULL,
          hash TEXT,
          kind TEXT NOT NULL
        ) WITHOUT ROWID;
        CREATE INDEX attachments_name ON attachments(name_key);

        CREATE TABLE issues(
          path_key TEXT NOT NULL,
          path TEXT NOT NULL,
          kind TEXT NOT NULL,
          message TEXT NOT NULL,
          mtime REAL,
          size INTEGER,
          PRIMARY KEY(path_key, kind)
        ) WITHOUT ROWID;
        """
}
