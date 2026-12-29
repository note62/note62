import Foundation
import GRDB

extension IndexWriter {
    /// Replaces the chunks of a note. The vector of a chunk whose text did not change (same hash) is kept, so
    /// editing one paragraph embeds that paragraph again and not the whole note.
    static func replaceChunks(_ chunks: [NoteChunk], noteID: Int64, db: Database) throws {
        var kept: [String: [Data]] = [:]
        let sql = """
            SELECT c.text_hash, v.vector FROM chunks c JOIN chunk_vectors v ON v.chunk_id = c.id
            WHERE c.note_id = ? ORDER BY c.ordinal
            """
        for row in try Row.fetchAll(db, sql: sql, arguments: [noteID]) {
            kept[row["text_hash"], default: []].append(row["vector"])
        }
        try db.run("DELETE FROM chunks WHERE note_id = ?", [noteID])
        for chunk in chunks {
            try db.run(
                "INSERT INTO chunks(note_id, ordinal, line, heading, text, text_hash) VALUES (?,?,?,?,?,?)",
                [noteID, chunk.ordinal, chunk.line, chunk.heading, chunk.text, chunk.hash])
            if var vectors = kept[chunk.hash], !vectors.isEmpty {
                let vector = vectors.removeFirst()
                kept[chunk.hash] = vectors
                try db.run(
                    "INSERT INTO chunk_vectors(chunk_id, vector) VALUES (?,?)", [db.lastInsertedRowID, vector])
            }
        }
    }

    /// Forgets the text found in an attachment (the file changed or is gone).
    static func removeAttachmentText(pathKey: String, db: Database) throws {
        guard
            let id = try Int64.fetchOne(
                db, sql: "SELECT id FROM attachment_text WHERE path_key = ?", arguments: [pathKey])
        else { return }
        try db.run("DELETE FROM attachment_fts WHERE rowid = ?", [id])
        try db.run("DELETE FROM attachment_text WHERE id = ?", [id])
    }

    /// Forgets the text of attachments that no note of the index uses (the last note that did was removed, for
    /// example because it was locked). Returns how many files lost their text.
    static func removeUnusedAttachmentText(db: Database) throws -> Int {
        let unused = try Int64.fetchAll(
            db,
            sql: """
                SELECT t.id FROM attachment_text t LEFT JOIN attachments a ON a.path_key = t.path_key
                WHERE a.path IS NULL
                   OR (a.kind != 'data' AND NOT EXISTS (SELECT 1 FROM links l WHERE l.target_attachment = a.path))
                """)
        for id in unused {
            try db.run("DELETE FROM attachment_fts WHERE rowid = ?", [id])
            try db.run("DELETE FROM attachment_text WHERE id = ?", [id])
        }
        return unused.count
    }

    /// Stores the text of an attachment (an empty text says the file was looked at and has none).
    static func storeAttachmentText(
        pathKey: String, version: (mtime: Double, size: Int), found: ExtractedText, db: Database
    ) throws {
        try removeAttachmentText(pathKey: pathKey, db: db)
        try db.run(
            "INSERT INTO attachment_text(path_key, mtime, size, source, text, words) VALUES (?,?,?,?,?,?)",
            [pathKey, version.mtime, version.size, found.source, found.text, found.wordCount])
        if !found.text.isEmpty {
            try db.run(
                "INSERT INTO attachment_fts(rowid, text) VALUES (?,?)",
                [
                    db.lastInsertedRowID,
                    UnspacedText.separated(found.text.precomposedStringWithCanonicalMapping),
                ])
        }
    }
}
