import Foundation
import GRDB
import VaultKit

/// The text found in an attachment.
public struct ExtractedText: Sendable, Hashable {
    /// `ocr` (text recognized in an image), `pdf-text` (the text layer of a PDF) or `pdf-ocr` (text recognized on
    /// pages of a PDF that have no text layer, with the text layer of the others).
    public var source: String
    public var text: String

    public init(source: String, text: String) {
        self.source = source
        self.text = text
    }
}

/// Reads the text of an image or a PDF (docs/17, "OCR obrázků a PDF"). ``SystemAttachmentTextExtractor`` does it
/// with Vision and PDFKit; there is none where those do not exist (Linux).
public protocol AttachmentTextExtractor: Sendable {
    /// - Parameter kind: `image` or `pdf` (``IndexedAttachment/kind``).
    /// - Returns: nil for a file that cannot be read as that kind.
    func extractText(from url: URL, kind: String) throws -> ExtractedText?
}

/// What one run of the ``IndexEnricher`` did.
public struct EnrichmentReport: Sendable, Hashable {
    public var embeddedChunks = 0
    /// Chunks the embedder could not embed.
    public var failedChunks = 0
    public var attachmentsRead = 0
    public var duration: TimeInterval = 0
}

/// The slow, optional work on top of the index that runs in the background (docs/17): vectors for the parts of
/// notes (semantic search) and the text of images and PDFs (OCR). The full text of the notes is there before, and
/// searches work with what is done. Everything runs in the process, nothing is sent anywhere.
///
/// Run it with a low priority (`Task(priority: .utility)`) after each run of the ``VaultIndexer``; it does what
/// is missing and returns. A call while a run is in progress is merged into it. Cancel the task to stop; what was
/// written stays and the next run continues.
///
/// Locked notes are not in the index (docs/16), so nothing of them gets here; the vectors and the attachment text
/// of a note that was locked leave the index with the note.
public actor IndexEnricher {
    public struct Configuration: Sendable {
        /// Chunks embedded per transaction.
        public var embeddingBatchSize = 32
        /// Attachments read per transaction.
        public var attachmentBatchSize = 4
        /// Files above this size are not read (a recorded as having no text).
        public var maxAttachmentBytes = 64 * 1_048_576

        public init() {}
    }

    private let vault: Vault
    private let index: VaultIndex
    private let embedder: (any TextEmbedder)?
    private let extractor: (any AttachmentTextExtractor)?
    private let configuration: Configuration
    private var running = false
    private var rerun = false

    /// A nil `embedder` or `extractor` switches that part off.
    public init(
        vault: Vault, index: VaultIndex, embedder: (any TextEmbedder)?, extractor: (any AttachmentTextExtractor)?,
        configuration: Configuration = Configuration()
    ) {
        self.vault = vault
        self.index = index
        self.embedder = embedder
        self.extractor = extractor
        self.configuration = configuration
    }

    /// Does the work that is missing. Returns when there is none (the report of a call that was merged into a run
    /// in progress is empty).
    @discardableResult
    public func run() async throws -> EnrichmentReport {
        if running {
            rerun = true
            return EnrichmentReport()
        }
        running = true
        defer { running = false }
        let started = Date()
        var report = EnrichmentReport()
        repeat {
            rerun = false
            if let embedder { try await embed(with: embedder, report: &report) }
            if let extractor { try await readAttachments(with: extractor, report: &report) }
        } while rerun
        report.duration = Date().timeIntervalSince(started)
        return report
    }

    // MARK: Embeddings

    private struct PendingChunk: Sendable {
        var id: Int64
        var hash: String
        var text: String
    }

    private func embed(with embedder: any TextEmbedder, report: inout EnrichmentReport) async throws {
        let model = embedder.modelID
        try await index.write { db in
            let stored = try String.fetchOne(
                db, sql: "SELECT value FROM meta WHERE key = ?", arguments: [VaultIndex.embeddingModelKey])
            guard stored != model else { return }
            // Vectors of another model cannot be compared with the new ones: they are made again.
            try db.run("DELETE FROM chunk_vectors")
            try db.run(
                "INSERT OR REPLACE INTO meta(key, value) VALUES (?, ?)", [VaultIndex.embeddingModelKey, model])
        }
        var failed = Set<Int64>()
        var progress = true
        while progress {
            progress = false
            var after: Int64 = 0
            while true {
                try Task.checkCancellation()
                let size = configuration.embeddingBatchSize
                let last = after
                let batch = try await index.read { db -> [PendingChunk] in
                    try Row.fetchAll(
                        db,
                        sql: """
                            SELECT c.id, c.text_hash, n.title, c.heading, c.text FROM chunks c
                            JOIN notes n ON n.id = c.note_id
                            WHERE c.id > ? AND NOT EXISTS (SELECT 1 FROM chunk_vectors v WHERE v.chunk_id = c.id)
                            ORDER BY c.id LIMIT ?
                            """, arguments: [last, size]
                    ).map {
                        PendingChunk(
                            id: $0["id"], hash: $0["text_hash"],
                            text: NoteChunk.embeddedText(title: $0["title"], heading: $0["heading"], text: $0["text"]))
                    }
                }
                guard let lastChunk = batch.last else { break }
                after = lastChunk.id
                var vectors: [(PendingChunk, Data)] = []
                for chunk in batch where !failed.contains(chunk.id) {
                    try Task.checkCancellation()
                    do {
                        let vector = VectorMath.normalized(try embedder.embed(chunk.text))
                        vectors.append((chunk, VectorMath.encode(vector)))
                    } catch is CancellationError {
                        throw CancellationError()
                    } catch {
                        failed.insert(chunk.id)
                    }
                }
                let toWrite = vectors
                // Only a chunk that is still the same (the note may have changed meanwhile) gets the vector.
                try await index.write { db in
                    for (chunk, vector) in toWrite {
                        try db.run(
                            """
                            INSERT OR REPLACE INTO chunk_vectors(chunk_id, vector)
                            SELECT id, ? FROM chunks WHERE id = ? AND text_hash = ?
                            """, [vector, chunk.id, chunk.hash])
                    }
                }
                report.embeddedChunks += vectors.count
                if !vectors.isEmpty { progress = true }
                await Task.yield()
            }
        }
        report.failedChunks += failed.count
    }

    // MARK: Attachments

    private struct PendingAttachment: Sendable {
        var path: String
        var pathKey: String
        var mtime: Double
        var size: Int
        var kind: String
    }

    private func readAttachments(
        with extractor: any AttachmentTextExtractor, report: inout EnrichmentReport
    ) async throws {
        var after = ""
        while true {
            try Task.checkCancellation()
            let size = configuration.attachmentBatchSize
            let last = after
            let batch = try await index.read { db -> [PendingAttachment] in
                try Row.fetchAll(
                    db,
                    sql: """
                        SELECT a.path, a.path_key, a.mtime, a.size, a.kind FROM attachments a
                        LEFT JOIN attachment_text t ON t.path_key = a.path_key
                        WHERE a.kind IN ('image', 'pdf') AND a.path_key > ?
                          AND (t.id IS NULL OR t.mtime != a.mtime OR t.size != a.size)
                        ORDER BY a.path_key LIMIT ?
                        """, arguments: [last, size]
                ).map {
                    PendingAttachment(
                        path: $0["path"], pathKey: $0["path_key"], mtime: $0["mtime"], size: $0["size"],
                        kind: $0["kind"])
                }
            }
            guard let lastItem = batch.last else { break }
            after = lastItem.pathKey
            var results: [(PendingAttachment, ExtractedText)] = []
            for item in batch {
                try Task.checkCancellation()
                results.append((item, read(item, with: extractor)))
            }
            let toWrite = results
            try await index.write { db in
                for (item, found) in toWrite {
                    // The file may have changed or gone since it was read.
                    let current = try Row.fetchOne(
                        db, sql: "SELECT mtime, size FROM attachments WHERE path_key = ?", arguments: [item.pathKey])
                    guard let current, (current["mtime"] as Double) == item.mtime, (current["size"] as Int) == item.size
                    else { continue }
                    try IndexWriter.storeAttachmentText(
                        pathKey: item.pathKey, version: (item.mtime, item.size), found: found, db: db)
                }
            }
            report.attachmentsRead += results.count
            await Task.yield()
        }
    }

    /// The text of one file; a file that cannot be read is recorded as having no text, so that it is not tried
    /// again until it changes.
    private func read(_ item: PendingAttachment, with extractor: any AttachmentTextExtractor) -> ExtractedText {
        let none = ExtractedText(source: "none", text: "")
        guard item.size <= configuration.maxAttachmentBytes, let url = try? vault.url(for: item.path) else {
            return none
        }
        let found = try? extractor.extractText(from: url, kind: item.kind)
        return found ?? none
    }
}
