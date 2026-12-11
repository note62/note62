import Foundation
import GRDB

/// The schema of the index. It is a cache: a database with a schema this build does not know (written by a newer
/// build), with other contents than `contentVersion` describes, or a damaged one is deleted and rebuilt from the
/// files (docs/01, "co se smí mazat"). Migrations only exist for the future: while the index is cheap to rebuild,
/// bumping `contentVersion` is the way to change what is stored.
enum Schema {
    /// Changes whenever the way notes are parsed or stored changes in a way that old rows would not match a fresh
    /// index. A different value rebuilds the index.
    static let contentVersion = 4
    static let formatName = "note62-index"

    static func migrator() -> DatabaseMigrator {
        var migrator = DatabaseMigrator()
        migrator.registerMigration("v1") { db in
            try db.execute(sql: v1)
        }
        return migrator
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
          frontmatter TEXT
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
