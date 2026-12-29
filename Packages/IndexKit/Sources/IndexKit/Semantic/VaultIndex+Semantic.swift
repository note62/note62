import Foundation
import GRDB

/// How ``VaultIndex/hybridSearch(_:embedder:mode:limit:folder:prefixLast:)`` ranks (docs/17).
public enum SearchMode: Sendable, Hashable {
    /// The full text, the semantic search and the text of attachments, merged into one list.
    case hybrid
    /// The full text and the text of attachments ("Přesně").
    case exact
    /// The semantic search only ("Podle významu").
    case semantic
}

/// Where a ranked hit came from.
public struct HitSources: OptionSet, Sendable, Hashable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }

    /// The words are in the title or the body.
    public static let fulltext = HitSources(rawValue: 1)
    /// A part of the note means something close to the query.
    public static let semantic = HitSources(rawValue: 2)
    /// The words are in the text of an attachment the note uses.
    public static let attachment = HitSources(rawValue: 4)
}

/// A note found by ``VaultIndex/hybridSearch(_:embedder:mode:limit:folder:prefixLast:)``.
public struct RankedHit: Sendable, Hashable {
    public var note: IndexedNote
    /// The text around the match. The words are highlighted when they were found in a text; a part of a note that
    /// was found by its meaning has no highlights.
    public var snippet: Snippet
    /// Larger is better (the sum of `1 / (60 + position)` over the lists the note is in).
    public var score: Double
    /// The 0-based line the best matching part of the note starts on (only for a semantic match).
    public var line: Int?
    /// The attachment whose text matched, when the snippet is its text.
    public var attachment: String?
    public var sources: HitSources
}

/// The text of an attachment that matched, with the notes that use the attachment.
public struct AttachmentHit: Sendable, Hashable {
    public var attachment: IndexedAttachment
    public var snippet: Snippet
    /// Smaller is better (`bm25`).
    public var rank: Double
    /// Notes with a link or an embed of the attachment (by path).
    public var notes: [IndexedNote]
}

/// A part of a note whose meaning is close to the query.
public struct SemanticHit: Sendable, Hashable {
    public var note: IndexedNote
    /// The headings above the part.
    public var heading: String?
    /// The 0-based line the part starts on.
    public var line: Int
    /// The beginning of the text of the part.
    public var text: String
    /// The cosine of the query and the part, -1 to 1.
    public var similarity: Float
}

extension VaultIndex {
    static let embeddingModelKey = "embeddingModel"
    /// When the last run that read attachments ended (seconds since 1970).
    static let attachmentsReadAtKey = "attachmentsReadAt"
    /// The constant of Reciprocal Rank Fusion (Cormack et al.); 60 is the usual value.
    static let fusionConstant = 60.0
    static let previewCharacters = 240
    /// How many matching attachments are looked at when some may be refused.
    static let attachmentScanLimit = 2_000

    /// What is embedded so far (the background job works through the chunks of the notes).
    public func embeddingStatus() async throws -> EmbeddingStatus {
        try await read { db in
            let model = try String.fetchOne(
                db, sql: "SELECT value FROM meta WHERE key = ?", arguments: [Self.embeddingModelKey])
            return EmbeddingStatus(
                modelID: model,
                chunks: try Int.fetchOne(db, sql: "SELECT count(*) FROM chunks") ?? 0,
                embedded: try Int.fetchOne(db, sql: "SELECT count(*) FROM chunk_vectors") ?? 0)
        }
    }

    /// Removes everything the background work made: the vectors (the chunks of the notes stay, they are part of
    /// indexing), the model mark and the text of attachments. This is what switching the semantic search off does;
    /// call ``scrub()`` after it so that the text does not stay in the files of the index. `vectors` and
    /// `attachments` choose the parts (the search by meaning and the text of attachments are switched apart, #907).
    public func clearEnrichment(vectors: Bool = true, attachments: Bool = true) async throws {
        try await write { db in
            if vectors {
                try db.run("DELETE FROM chunk_vectors")
                try db.run("DELETE FROM chunk_failures")
                try db.run("DELETE FROM meta WHERE key = ?", [Self.embeddingModelKey])
            }
            if attachments {
                try db.run(
                    "DELETE FROM attachment_fts WHERE rowid IN (SELECT id FROM attachment_text WHERE source != 'text')")
                try db.run("DELETE FROM attachment_text WHERE source != 'text'")
                try db.run("DELETE FROM meta WHERE key = ?", [Self.attachmentsReadAtKey])
            }
        }
    }

    /// Whether the index has anything the background work made (vectors, the model mark, text of attachments), of
    /// the parts asked for.
    public func hasEnrichment(vectors: Bool = true, attachments: Bool = true) async throws -> Bool {
        try await read { db in
            let vectorSQL = "EXISTS (SELECT 1 FROM meta WHERE key = ?) OR EXISTS (SELECT 1 FROM chunk_vectors)"
            let attachmentSQL = "EXISTS (SELECT 1 FROM attachment_text WHERE source != 'text')"
            let parts: [String] = (vectors ? [vectorSQL] : []) + (attachments ? [attachmentSQL] : [])
            guard !parts.isEmpty else { return false }
            let sql: String = "SELECT " + parts.joined(separator: " OR ")
            let arguments: StatementArguments = vectors ? [Self.embeddingModelKey] : []
            return try Bool.fetchOne(db, sql: sql, arguments: arguments) ?? false
        }
    }

    // MARK: Semantic search

    /// Parts of notes whose meaning is close to `query`, one hit per note (its best part), best first. Compares the
    /// query with every stored vector (brute force). Works with the vectors there are: notes that are not embedded
    /// yet are simply not found. Returns nothing when the stored vectors are of another model than `embedder`.
    ///
    /// - Parameter allow: asked for the path of a note; one it refuses is skipped before `limit` counts, so hidden
    ///   notes do not take the places of the others.
    /// - Throws: whatever `embedder` throws for the query.
    public func semanticSearch(
        _ query: String, embedder: any TextEmbedder, limit: Int = 50, folder: String? = nil,
        allow: (@Sendable (String) -> Bool)? = nil
    ) async throws -> [SemanticHit] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard limit > 0, !trimmed.isEmpty else { return [] }
        let vector = VectorMath.normalized(try embedder.embed(trimmed))
        let model = embedder.modelID
        let region = Region(path: folder ?? "", subtree: true)
        return try await read { db in
            let stored = try String.fetchOne(
                db, sql: "SELECT value FROM meta WHERE key = ?", arguments: [Self.embeddingModelKey])
            guard stored == model else { return [] }
            let (condition, arguments) = region.sqlCondition(column: "n.path_key")
            var scorer = VectorScorer(query: vector)
            var best: [Int64: (score: Float, chunk: Int64)] = [:]
            var allowed: [Int64: Bool] = [:]
            let cursor = try Row.fetchCursor(
                db,
                sql: """
                    SELECT c.note_id, c.id, v.vector, n.path FROM chunk_vectors v
                    JOIN chunks c ON c.id = v.chunk_id JOIN notes n ON n.id = c.note_id WHERE \(condition)
                    """, arguments: arguments)
            while let row = try cursor.next() {
                let noteID: Int64 = row[0]
                let chunkID: Int64 = row[1]
                if let allow {
                    if allowed[noteID] == nil { allowed[noteID] = allow(row[3]) }
                    if allowed[noteID] != true { continue }
                }
                // The bytes belong to SQLite: they are used only inside the closure, before the cursor moves on.
                let score = try row.withUnsafeData(atIndex: 2) { data in
                    data.map { $0.withUnsafeBytes { scorer.score($0) } }
                }
                guard let score else { continue }
                if let current = best[noteID], current.score >= score { continue }
                best[noteID] = (score, chunkID)
            }
            let top = best.sorted {
                $0.value.score != $1.value.score ? $0.value.score > $1.value.score : $0.key < $1.key
            }
            .prefix(limit)
            var hits: [SemanticHit] = []
            for (_, entry) in top {
                guard
                    let row = try Row.fetchOne(
                        db,
                        sql: """
                            SELECT \(noteColumns), c.heading, c.line, c.text FROM chunks c
                            JOIN notes n ON n.id = c.note_id WHERE c.id = ?
                            """, arguments: [entry.chunk])
                else { continue }
                let text: String = row["text"]
                hits.append(
                    SemanticHit(
                        note: makeNote(row), heading: row["heading"], line: row["line"],
                        text: String(text.prefix(Self.previewCharacters)), similarity: entry.score))
            }
            return hits
        }
    }

    // MARK: Attachments

    /// Full text search in the text of attachments (the text recognized in images and read from PDFs). A hit is an
    /// attachment with the notes that use it; `folder` limits those notes, not the attachment.
    ///
    /// - Parameter allow: asked for the path of an attachment; one it refuses is skipped before `limit` counts, so
    ///   hidden files do not take the places of the others.
    public func searchAttachments(
        _ query: String, limit: Int = 50, folder: String? = nil, prefixLast: Bool = true,
        allow: (@Sendable (String) -> Bool)? = nil
    ) async throws -> [AttachmentHit] {
        guard let match = FTSQuery.match(query, prefixLast: prefixLast), limit > 0 else { return [] }
        let region = Region(path: folder ?? "", subtree: true)
        let excerptWords = SnippetBuilder.windowTokens(for: query)
        return try await read { db in
            // Files that are refused, or that no note of the folder uses, are dropped while reading, so that the limit
            // counts what stays; the scan is bounded.
            let filtering = allow != nil || folder != nil
            let cursor = try Row.fetchCursor(
                db,
                sql: """
                    SELECT a.path, a.name, a.size, a.mtime, a.kind, bm25(attachment_fts) AS rank,
                      snippet(attachment_fts, 0, char(2), char(3), '…', \(excerptWords)) AS snippet
                    FROM attachment_fts JOIN attachment_text t ON t.id = attachment_fts.rowid
                    JOIN attachments a ON a.path_key = t.path_key
                    WHERE attachment_fts MATCH ? AND a.kind != 'data' ORDER BY rank, a.path_key LIMIT ?
                    """, arguments: [match, filtering ? Self.attachmentScanLimit : limit])
            let (condition, arguments) = region.sqlCondition(column: "n.path_key")
            var hits: [AttachmentHit] = []
            while hits.count < limit, let row = try cursor.next() {
                let path: String = row["path"]
                if let allow, !allow(path) { continue }
                var all: StatementArguments = [path]
                all += arguments
                let notes = try Row.fetchAll(
                    db,
                    sql: """
                        SELECT DISTINCT \(noteColumns) FROM links l JOIN notes n ON n.id = l.from_note
                        WHERE l.target_attachment = ? AND \(condition) ORDER BY n.path_key
                        """, arguments: all
                ).map(makeNote)
                // An attachment that no note in the folder uses is not a result of a search in the folder.
                if folder != nil && notes.isEmpty { continue }
                hits.append(
                    AttachmentHit(
                        attachment: IndexedAttachment(
                            path: path, name: row["name"], size: row["size"],
                            modified: Date(timeIntervalSince1970: row["mtime"]), kind: row["kind"]),
                        snippet: FTSQuery.snippet(row["snippet"] ?? ""), rank: row["rank"], notes: notes))
            }
            return hits
        }
    }

    /// Full text search in the content of data files (JSON, YAML, XML, HTML; docs/17). A data file is not a note, but
    /// it is opened like one, so a hit carries a stand-in ``IndexedNote`` with its path and name (and no frontmatter).
    ///
    /// - Parameter allow: asked for the path of a file; one it refuses is skipped before `limit` counts.
    public func searchDataFiles(
        _ query: String, limit: Int = 50, folder: String? = nil, prefixLast: Bool = true,
        allow: (@Sendable (String) -> Bool)? = nil
    ) async throws -> [SearchHit] {
        guard let match = FTSQuery.match(query, prefixLast: prefixLast), limit > 0 else { return [] }
        let region = Region(path: folder ?? "", subtree: true)
        let builder = SnippetBuilder(query: query, prefixLast: prefixLast)
        let excerptWords = SnippetBuilder.windowTokens(for: query)
        return try await read { db in
            let (condition, arguments) = region.sqlCondition(column: "a.path_key")
            var all: StatementArguments = [match]
            all += arguments
            let cursor = try Row.fetchCursor(
                db,
                sql: """
                    SELECT a.path, a.name, a.size, a.mtime, t.id AS text_id, bm25(attachment_fts) AS rank
                    FROM attachment_fts JOIN attachment_text t ON t.id = attachment_fts.rowid
                    JOIN attachments a ON a.path_key = t.path_key
                    WHERE attachment_fts MATCH ? AND a.kind = 'data' AND \(condition) ORDER BY rank, a.path_key
                    """, arguments: all)
            var hits: [SearchHit] = []
            while hits.count < limit, let row = try cursor.next() {
                let path: String = row["path"]
                if let allow, !allow(path) { continue }
                // `snippet()` is costly: it is made for the accepted rows only, not for every match, and a long
                // file gets the bounded `SnippetBuilder` as a long note does (`snippet()` takes seconds on 1 MB).
                let textID: Int64 = row["text_id"]
                let snippet: String
                if let builder, (row["size"] as Int) > Self.longNoteBytes {
                    let text =
                        try String.fetchOne(
                            db, sql: "SELECT text FROM attachment_fts WHERE rowid = ?", arguments: [textID]) ?? ""
                    snippet = builder.snippet(in: text) ?? builder.opening(of: text)
                } else {
                    snippet =
                        try String.fetchOne(
                            db,
                            sql: """
                                SELECT snippet(attachment_fts, 0, char(2), char(3), '…', \(excerptWords)) FROM attachment_fts
                                WHERE attachment_fts MATCH ? AND rowid = ?
                                """, arguments: [match, textID]) ?? ""
                }
                let note = IndexedNote(
                    id: Self.standInID(for: path), path: path, title: row["name"],
                    modified: Date(timeIntervalSince1970: row["mtime"]), size: row["size"], hash: "",
                    frontmatterJSON: nil)
                hits.append(SearchHit(note: note, snippet: FTSQuery.snippet(snippet), rank: row["rank"]))
            }
            return hits
        }
    }

    /// A stable identity for the stand-in note of a data file (FNV-1a over the path, twice with other seeds).
    private static func standInID(for path: String) -> UUID {
        func fnv(_ seed: UInt64) -> UInt64 {
            path.utf8.reduce(seed) { ($0 ^ UInt64($1)) &* 0x100_0000_01b3 }
        }
        var bytes = [UInt8](repeating: 0, count: 16)
        for (offset, value) in [fnv(0xcbf2_9ce4_8422_2325), fnv(0x8422_2325_cbf2_9ce4)].enumerated() {
            for index in 0..<8 { bytes[offset * 8 + index] = UInt8(truncatingIfNeeded: value >> (8 * UInt64(index))) }
        }
        return UUID(
            uuid: (
                bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
                bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]
            ))
    }

    /// What the reading of attachments found (Settings › Attachments, #908).
    public struct AttachmentStatistics: Sendable, Hashable {
        /// PDFs whose text layer was read.
        public var pdfsWithText = 0
        /// PDFs with pages that had to be recognized (scans).
        public var scannedPDFs = 0
        /// Images, with the text recognized or without any.
        public var images = 0
        /// Words in all the text that was read.
        public var words = 0
        /// Files left out because they are over the size limit.
        public var tooLarge = 0
        /// Files that were not read in time or that the reader could not read.
        public var failed = 0
        /// When the last run that read attachments ended.
        public var lastRun: Date?

        public init() {}
    }

    /// The counts for Settings › Attachments, from what was stored (no text is read). `maxBytes` is the size over
    /// which a file is not read (``IndexEnricher/Configuration/maxAttachmentBytes``).
    public func attachmentStatistics(
        maxBytes: Int = IndexEnricher.Configuration().maxAttachmentBytes
    ) async throws -> AttachmentStatistics {
        try await read { db in try Self.attachmentStatistics(db, maxBytes: maxBytes) }
    }

    static func attachmentStatistics(_ db: Database, maxBytes: Int) throws -> AttachmentStatistics {
        var result = AttachmentStatistics()
        let rows = try Row.fetchAll(
            db,
            sql: """
                SELECT t.source AS source, count(*) AS files, sum(t.words) AS words, sum(t.size > ?) AS big
                FROM attachment_text t
                WHERE t.source != 'text' AND t.source NOT LIKE 'pending:%' GROUP BY t.source
                """, arguments: [maxBytes])
        for row in rows {
            let files: Int = row["files"]
            switch row["source"] as String {
            case "pdf-text": result.pdfsWithText += files
            case "pdf-ocr": result.scannedPDFs += files
            case "ocr": result.images += files
            case "error": result.failed += files
            case "none": result.tooLarge += row["big"] as Int? ?? 0
            default: break
            }
            result.words += row["words"] as Int? ?? 0
        }
        let stamp = try String.fetchOne(
            db, sql: "SELECT value FROM meta WHERE key = ?", arguments: [Self.attachmentsReadAtKey])
        if let seconds = stamp.flatMap({ Double($0) }) {
            result.lastRun = Date(timeIntervalSince1970: seconds)
        }
        return result
    }

    /// A number that changes when the background work adds vectors or text of attachments (to see whether a search
    /// that is open has anything new to show).
    public func enrichmentStamp() async throws -> Int {
        try await read { db in
            let sql = "SELECT (SELECT count(*) FROM chunk_vectors) + (SELECT count(*) FROM attachment_text)"
            return try Int.fetchOne(db, sql: sql) ?? 0
        }
    }

    /// How much the background work still has to do: chunks without a vector (and not refused by the embedder) and
    /// images and PDFs, used by a note, whose text was not read yet.
    public struct EnrichmentBacklog: Sendable, Hashable {
        public var chunks: Int
        public var attachments: Int
        public var isEmpty: Bool { chunks + attachments == 0 }
    }

    /// - Parameters:
    ///   - chunks: count the chunks (false when the device has no embedding model, so nothing will ever embed them).
    ///   - attachments: count the attachments (false when the device cannot read images and PDFs).
    public func enrichmentBacklog(
        chunks wantChunks: Bool = true, attachments wantAttachments: Bool = true
    ) async throws -> EnrichmentBacklog {
        try await read { db in
            EnrichmentBacklog(
                chunks: wantChunks ? try Self.chunkBacklog(db) : 0,
                attachments: wantAttachments ? try Self.attachmentBacklog(db) : 0)
        }
    }

    private static func chunkBacklog(_ db: Database) throws -> Int {
        let sql = """
            SELECT count(*) FROM chunks c
            WHERE NOT EXISTS (SELECT 1 FROM chunk_vectors v WHERE v.chunk_id = c.id)
              AND NOT EXISTS (SELECT 1 FROM chunk_failures f WHERE f.chunk_id = c.id)
            """
        return try Int.fetchOne(db, sql: sql) ?? 0
    }

    private static func attachmentBacklog(_ db: Database) throws -> Int {
        let sql = """
            SELECT count(*) FROM attachments a LEFT JOIN attachment_text t ON t.path_key = a.path_key
            WHERE a.kind IN ('image', 'pdf') AND (t.id IS NULL OR t.mtime != a.mtime OR t.size != a.size)
              AND EXISTS (SELECT 1 FROM links l WHERE l.target_attachment = a.path)
            """
        return try Int.fetchOne(db, sql: sql) ?? 0
    }

    // MARK: Hybrid

    /// One list of notes for what a user typed: the full text, the meaning (when there is an `embedder` and
    /// vectors) and the text of attachments, merged with Reciprocal Rank Fusion. Without vectors (not computed
    /// yet, another model, no embedder) the result is the full text, so the search works while the embeddings are
    /// still being made.
    ///
    /// - Parameters:
    ///   - embedder: the model that made the vectors in the index; nil when the device has none.
    ///   - limit: the number of notes returned; each list is read deeper than that, so the merge is not cut short.
    ///   - allowNote: asked for the path of every note before the lists are merged; a note it refuses is dropped, so
    ///     it does not even take a place in the ranking (hosts use it for folders hidden from agents).
    ///   - allowAttachment: asked for the path of every attachment whose text matched; an attachment it refuses is
    ///     dropped before the lists are merged, so neither its text nor the fact that it matched shows (hosts use it
    ///     for folders that are hidden from agents). A semantic or an exact hit of an embedder that cannot embed the
    ///     query (no letters in it) is simply empty.
    /// - Throws: ``IndexError/unavailable(_:)`` for ``SearchMode/semantic`` without an embedder.
    public func hybridSearch(
        _ query: String, embedder: (any TextEmbedder)? = nil, mode: SearchMode = .hybrid, limit: Int = 50,
        folder: String? = nil, prefixLast: Bool = true, allowNote: (@Sendable (String) -> Bool)? = nil,
        allowAttachment: (@Sendable (String) -> Bool)? = nil
    ) async throws -> [RankedHit] {
        if mode == .semantic && embedder == nil {
            throw IndexError.unavailable("semantic search needs an embedding model, and this device has none")
        }
        guard limit > 0 else { return [] }
        let depth = max(limit, 50)
        var fulltext: [SearchHit] = []
        var attachments: [AttachmentHit] = []
        var semantic: [SemanticHit] = []
        if mode != .semantic {
            fulltext = try await search(
                query, limit: depth, folder: folder, prefixLast: prefixLast, allow: allowNote)
            attachments = try await searchAttachments(
                query, limit: depth, folder: folder, prefixLast: prefixLast, allow: allowAttachment)
            // The content of JSON, YAML, XML and HTML files counts as the text of a note.
            fulltext += try await searchDataFiles(
                query, limit: depth, folder: folder, prefixLast: prefixLast, allow: allowNote)
            fulltext.sort { $0.rank != $1.rank ? $0.rank < $1.rank : $0.note.path < $1.note.path }
        }
        if mode != .exact, let embedder {
            do {
                semantic = try await semanticSearch(
                    query, embedder: embedder, limit: depth, folder: folder, allow: allowNote)
            } catch is EmbeddingError {
                // A query the model cannot embed (arrows, emoji) has no meaning to search for; the words still
                // count. Failures of the database and cancellation are not swallowed.
            }
        }
        if let allowNote {
            // The lists of notes are filtered while they are read, so the refused notes do not use up their depth.
            attachments = attachments.compactMap { hit in
                var hit = hit
                hit.notes = hit.notes.filter { allowNote($0.path) }
                return hit.notes.isEmpty ? nil : hit
            }
        }

        var merge = HitMerge()
        for (position, hit) in fulltext.enumerated() {
            merge.add(hit.note, position: position, sources: .fulltext, snippet: hit.snippet)
        }
        // A note that uses several matching attachments counts once, at the best of them.
        var attachmentNotes = Set<UUID>()
        for (position, hit) in attachments.enumerated() {
            for note in hit.notes where attachmentNotes.insert(note.id).inserted {
                merge.add(
                    note, position: position, sources: .attachment, snippet: hit.snippet,
                    attachment: hit.attachment.path)
            }
        }
        for (position, hit) in semantic.enumerated() {
            merge.add(
                hit.note, position: position, sources: .semantic, snippet: Snippet(text: hit.text, highlights: []),
                line: hit.line)
        }
        return Array(merge.ranked().prefix(limit))
    }
}

/// Reciprocal Rank Fusion of lists of notes.
private struct HitMerge {
    private var hits: [UUID: RankedHit] = [:]
    /// What the snippet of a hit comes from: the words of the text are the best thing to show, then the words of
    /// an attachment, then the meaning.
    private var snippetSource: [UUID: HitSources] = [:]

    mutating func add(
        _ note: IndexedNote, position: Int, sources: HitSources, snippet: Snippet, attachment: String? = nil,
        line: Int? = nil
    ) {
        let score = 1 / (VaultIndex.fusionConstant + Double(position + 1))
        guard var hit = hits[note.id] else {
            hits[note.id] = RankedHit(
                note: note, snippet: snippet, score: score, line: line, attachment: attachment, sources: sources)
            snippetSource[note.id] = sources
            return
        }
        hit.score += score
        hit.line = hit.line ?? line
        hit.sources.formUnion(sources)
        if Self.priority(sources) > Self.priority(snippetSource[note.id] ?? .semantic) {
            hit.snippet = snippet
            hit.attachment = attachment
            snippetSource[note.id] = sources
        }
        hits[note.id] = hit
    }

    private static func priority(_ sources: HitSources) -> Int {
        sources.contains(.fulltext) ? 3 : sources.contains(.attachment) ? 2 : 1
    }

    func ranked() -> [RankedHit] {
        hits.values.sorted {
            $0.score != $1.score ? $0.score > $1.score : $0.note.path.lowercased() < $1.note.path.lowercased()
        }
    }
}
