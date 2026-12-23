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

extension ExtractedText {
    /// The words of the text: pieces separated by white space.
    var wordCount: Int { Self.wordCount(of: text) }

    static func wordCount(of text: String) -> Int {
        var count = 0
        var inWord = false
        for scalar in text.unicodeScalars {
            if CharacterSet.whitespacesAndNewlines.contains(scalar) {
                inWord = false
            } else if !inWord {
                inWord = true
                count += 1
            }
        }
        return count
    }
}

/// Reads the text of an image or a PDF (docs/17, "OCR obrázků a PDF"). ``SystemAttachmentTextExtractor`` does it
/// with Vision and PDFKit; there is none where those do not exist (Linux).
public protocol AttachmentTextExtractor: Sendable {
    /// Called on a thread of its own, one file at a time.
    ///
    /// - Parameters:
    ///   - kind: `image` or `pdf` (``IndexedAttachment/kind``).
    ///   - control: tells when to stop (the job was cancelled, or the file took too long); an extractor looks at it
    ///     between pages and throws `CancellationError` when cancelled.
    /// - Returns: nil for a file that cannot be read as that kind.
    func extractText(from url: URL, kind: String, control: ExtractionControl) throws -> ExtractedText?

    /// Loads what the first ``extractText(from:kind:control:)`` would load (the models of the system), so that the
    /// first file does not wait for it. Called on a thread of its own while the notes are embedded; the default
    /// does nothing.
    func prepare()
}

extension AttachmentTextExtractor {
    public func prepare() {}
}

/// The way to stop an extraction that is running on another thread.
public final class ExtractionControl: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelledFlag = false
    private let deadline: Date

    /// - Parameter timeout: seconds after which ``isOverdue`` is true.
    public init(timeout: TimeInterval = 120) {
        deadline = Date().addingTimeInterval(timeout)
    }

    func cancel() { lock.withLock { cancelledFlag = true } }

    public var isCancelled: Bool { lock.withLock { cancelledFlag } }
    public var isOverdue: Bool { Date() > deadline }
}

/// What one run of the ``IndexEnricher`` did.
public struct EnrichmentReport: Sendable, Hashable {
    public var embeddedChunks = 0
    /// Chunks the embedder could not embed.
    public var failedChunks = 0
    public var attachmentsRead = 0
    /// Files whose text was removed because no note uses them any more (the index files should be scrubbed).
    public var attachmentTextsRemoved = 0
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
        public var embeddingBatchSize = 1_024
        /// Chunks embedded at the same time at most (the embedder may allow fewer, ``TextEmbedder/concurrency``).
        public var maxEmbeddingWorkers = 8
        /// The priority of the threads that embed.
        public var embeddingQoS: DispatchQoS.QoSClass = .userInitiated
        /// Attachments read per transaction.
        public var attachmentBatchSize = 4
        /// Files above this size are not read (recorded as having no text).
        public var maxAttachmentBytes = 64 * 1_048_576
        /// Seconds one file may take; a file that takes longer gets what was read so far.
        public var attachmentTimeout: TimeInterval = 120
        /// Seconds an extractor that ignores its ``ExtractionControl`` gets after the timeout; then the file is
        /// given up (recorded as an error) and the run goes on.
        public var attachmentGrace: TimeInterval = 15
        /// The priority of the threads that read attachments (and of their watchdogs). `utility` gets almost no
        /// processor on a busy machine: the first image then waited minutes for the model of Vision (#892).
        public var attachmentQoS: DispatchQoS.QoSClass = .userInitiated
        /// Prepares the models of the extractor once (the app shares it with the preparation it starts when a vault
        /// opens, #907).
        public var modelWarmup = AttachmentModelWarmup.shared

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
            if let extractor { try await prepareIfNeeded(extractor) }
            if let embedder { try await embed(with: embedder, report: &report) }
            // The notes go first: reading stops between files when new chunks wait, and goes on after them.
            if let extractor, try await readAttachments(with: extractor, report: &report) { rerun = true }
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
            try db.run("DELETE FROM chunk_failures")  // another model may manage what this one refused
            try db.run(
                "INSERT OR REPLACE INTO meta(key, value) VALUES (?, ?)", [VaultIndex.embeddingModelKey, model])
        }
        var failedChunks = 0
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
                              AND NOT EXISTS (SELECT 1 FROM chunk_failures f WHERE f.chunk_id = c.id)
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
                var refused: [PendingChunk] = []
                let outcomes = try await Self.embedConcurrently(
                    batch, with: embedder, workers: min(embedder.concurrency, configuration.maxEmbeddingWorkers),
                    qos: configuration.embeddingQoS)
                for (chunk, outcome) in zip(batch, outcomes) {
                    if let outcome { vectors.append((chunk, outcome)) } else { refused.append(chunk) }
                }
                let toWrite = vectors
                let toMark = refused
                // Only a chunk that is still the same (the note may have changed meanwhile) gets the vector.
                try await index.write { db in
                    for (chunk, vector) in toWrite {
                        try db.run(
                            """
                            INSERT OR REPLACE INTO chunk_vectors(chunk_id, vector)
                            SELECT id, ? FROM chunks WHERE id = ? AND text_hash = ?
                            """, [vector, chunk.id, chunk.hash])
                    }
                    // A refused chunk is settled: it is not tried again until its note or the model changes.
                    for chunk in toMark {
                        try db.run(
                            """
                            INSERT OR REPLACE INTO chunk_failures(chunk_id)
                            SELECT id FROM chunks WHERE id = ? AND text_hash = ?
                            """, [chunk.id, chunk.hash])
                    }
                }
                report.embeddedChunks += vectors.count
                failedChunks += refused.count
                if !vectors.isEmpty { progress = true }
                await Task.yield()
            }
        }
        report.failedChunks += failedChunks
    }

    /// Embeds the chunks, `workers` calls of the embedder at a time (each gets `TextEmbedder/batchSize` chunks),
    /// on threads of their own (a call of the model blocks for milliseconds, which the threads of the Swift
    /// concurrency pool must not do). The result at an index is the encoded vector of the chunk at that index, nil
    /// for a chunk the embedder refused. Throws `CancellationError` when the job is cancelled; the workers stop
    /// after the call they are in.
    private static func embedConcurrently(
        _ chunks: [PendingChunk], with embedder: any TextEmbedder, workers: Int, qos: DispatchQoS.QoSClass
    ) async throws -> [Data?] {
        let size = max(1, embedder.batchSize)
        let slices = stride(from: 0, to: chunks.count, by: size).map { $0..<min(chunks.count, $0 + size) }
        let run = ConcurrentEmbedding(count: chunks.count, slices: slices.count)
        await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                DispatchQueue.global(qos: qos).async {
                    DispatchQueue.concurrentPerform(iterations: max(1, min(workers, slices.count))) { _ in
                        while let slice = run.next().map({ slices[$0] }) {
                            do {
                                let vectors = try embedder.embed(batch: chunks[slice].map(\.text))
                                for (position, vector) in zip(slice, vectors) {
                                    // nil: refused, settled below and not tried again
                                    run.store(vector.map { VectorMath.encode(VectorMath.normalized($0)) }, at: position)
                                }
                            } catch {
                                run.cancel()  // only CancellationError is thrown
                            }
                        }
                    }
                    continuation.resume()
                }
            }
        } onCancel: {
            run.cancel()
        }
        try Task.checkCancellation()
        if run.isCancelled { throw CancellationError() }  // the embedder itself gave up
        return run.results
    }

    // MARK: Attachments

    private struct PendingAttachment: Sendable {
        var path: String
        var pathKey: String
        var mtime: Double
        var size: Int
        var kind: String
        /// How many times an earlier process started reading the file and did not finish.
        var attempts: Int
    }

    /// Names this run of the process. A `pending` mark made by it was left by a job that was cancelled; one made
    /// by another run was left by a process that died while it read the file.
    static let runID = UUID().uuidString
    /// How many times a file may be tried when the process died while reading it.
    static let maxAttempts = 2

    /// Marks that earlier jobs left: a cancelled job of this process gives the file back to the queue; a process
    /// that died reading the file gets one more try, and then the file is recorded as having no text.
    static func settleMarks(db: Database) throws {
        let rows = try Row.fetchAll(db, sql: "SELECT id, source FROM attachment_text WHERE source LIKE 'pending:%'")
        for row in rows {
            let id: Int64 = row["id"]
            let parts = (row["source"] as String).split(separator: ":")
            let run = parts.count > 1 ? String(parts[1]) : ""
            let attempt = parts.count > 2 ? Int(parts[2]) ?? maxAttempts : maxAttempts
            if run == runID {
                try db.run("DELETE FROM attachment_text WHERE id = ?", [id])
            } else if attempt >= maxAttempts {
                try db.run("UPDATE attachment_text SET source = 'none' WHERE id = ?", [id])
            } else {
                // mtime -1 makes the file look changed, so that it is read again; the source keeps the count.
                try db.run("UPDATE attachment_text SET source = 'retry:\(attempt)', mtime = -1 WHERE id = ?", [id])
            }
        }
    }

    /// Starts loading the models of the extractor on a thread of its own when there are files to read, so that it
    /// runs while the notes are embedded and the first file does not wait for it (on a busy machine the first
    /// recognition took minutes, #892). Once per ``Configuration/modelWarmup``; the app has usually started it when
    /// the vault opened.
    private func prepareIfNeeded(_ extractor: any AttachmentTextExtractor) async throws {
        let warmup = configuration.modelWarmup
        guard warmup.current == .idle, try await index.enrichmentBacklog(chunks: false).attachments > 0 else { return }
        warmup.start(extractor, qos: QualityOfService(configuration.attachmentQoS))
    }

    /// Whether chunks wait for a vector (a note changed while attachments are read).
    private func chunksWaiting() async throws -> Bool {
        guard embedder != nil else { return false }
        return try await index.read { db in
            try Bool.fetchOne(
                db,
                sql: """
                    SELECT EXISTS (SELECT 1 FROM chunks c
                    WHERE NOT EXISTS (SELECT 1 FROM chunk_vectors v WHERE v.chunk_id = c.id)
                      AND NOT EXISTS (SELECT 1 FROM chunk_failures f WHERE f.chunk_id = c.id))
                    """) ?? false
        }
    }

    /// Reads the files that have no text yet. Returns true when it stopped early because chunks wait for a vector
    /// (after one file at least, so every call gets further): the run embeds them and comes back.
    private func readAttachments(
        with extractor: any AttachmentTextExtractor, report: inout EnrichmentReport
    ) async throws -> Bool {
        let removed = try await index.write { db -> Int in
            try Self.settleMarks(db: db)
            return try IndexWriter.removeUnusedAttachmentText(db: db)
        }
        report.attachmentTextsRemoved += removed
        // The text that no note uses any more (a note was locked) must not stay in the free pages of the files.
        if removed > 0 { try await index.scrub() }
        var after = ""
        let before = report.attachmentsRead
        // The time of the last run that read something, also when the run stops early for the notes.
        func markRun() async throws {
            guard report.attachmentsRead > before else { return }
            let stamp = String(Date().timeIntervalSince1970)
            try await index.write { db in
                try db.run(
                    "INSERT OR REPLACE INTO meta(key, value) VALUES (?, ?)", [VaultIndex.attachmentsReadAtKey, stamp])
            }
        }
        while true {
            try Task.checkCancellation()
            let size = configuration.attachmentBatchSize
            let last = after
            // Only files a note of the index uses are read: what is in the index is what the notes show, and a note
            // that was locked is not in the index, so what only it used is not read (docs/16).
            let batch = try await index.read { db -> [PendingAttachment] in
                try Row.fetchAll(
                    db,
                    sql: """
                        SELECT a.path, a.path_key, a.mtime, a.size, a.kind, t.source AS previous FROM attachments a
                        LEFT JOIN attachment_text t ON t.path_key = a.path_key
                        WHERE a.kind IN ('image', 'pdf') AND a.path_key > ?
                          AND (t.id IS NULL OR t.mtime != a.mtime OR t.size != a.size)
                          AND EXISTS (SELECT 1 FROM links l WHERE l.target_attachment = a.path)
                        ORDER BY a.path_key LIMIT ?
                        """, arguments: [last, size]
                ).map {
                    let previous: String? = $0["previous"]
                    return PendingAttachment(
                        path: $0["path"], pathKey: $0["path_key"], mtime: $0["mtime"], size: $0["size"],
                        kind: $0["kind"],
                        attempts: previous.flatMap { $0.hasPrefix("retry:") ? Int($0.dropFirst(6)) : nil } ?? 0)
                }
            }
            guard let lastItem = batch.last else { break }
            after = lastItem.pathKey
            for item in batch {
                try Task.checkCancellation()
                // Not downloaded: it stays to be read, not recorded as having no text.
                guard vault.isDownloaded(item.path) else { continue }
                try await readOne(item, with: extractor)
                report.attachmentsRead += 1
                if try await chunksWaiting() {
                    try await markRun()
                    return true
                }
            }
            await Task.yield()
        }
        try await markRun()
        return false
    }

    /// Reads one file: a `pending` mark first (so that a file that takes the process down is not tried again and
    /// again), then the text. The writes after the mark run outside the cancelled job, which would refuse them.
    private func readOne(_ item: PendingAttachment, with extractor: any AttachmentTextExtractor) async throws {
        let version = (mtime: item.mtime, size: item.size)
        let key = item.pathKey
        let mark = ExtractedText(source: "pending:\(Self.runID):\(item.attempts + 1)", text: "")
        try await index.write { db in
            try IndexWriter.storeAttachmentText(pathKey: key, version: version, found: mark, db: db)
        }
        let index = index
        let found: ExtractedText
        do {
            found = try await extract(item, with: extractor)
        } catch {
            // Cancelled: the file was not read and goes back to the queue (the next run does that too, should this
            // write not happen).
            await Task.detached {
                try? await index.write { db in
                    try db.run(
                        "DELETE FROM attachment_fts WHERE rowid IN (SELECT id FROM attachment_text WHERE path_key = ?)",
                        [key])
                    try db.run("DELETE FROM attachment_text WHERE path_key = ? AND source LIKE 'pending:%'", [key])
                }
            }.value
            throw error
        }
        try await Task.detached {
            try await index.write { db in
                // The file may have changed or gone since it was read, or the last note that used it too.
                let current = try Row.fetchOne(
                    db,
                    sql: """
                        SELECT mtime, size, EXISTS (SELECT 1 FROM links l WHERE l.target_attachment = path) AS used
                        FROM attachments WHERE path_key = ?
                        """, arguments: [key])
                guard let current, (current["mtime"] as Double) == version.mtime,
                    (current["size"] as Int) == version.size, current["used"] as Bool
                else {
                    try IndexWriter.removeAttachmentText(pathKey: key, db: db)
                    return
                }
                try IndexWriter.storeAttachmentText(pathKey: key, version: version, found: found, db: db)
            }
        }.value
    }

    /// The text of one file; a file that cannot be read, that makes the extractor throw or that it does not come
    /// back from in time (the timeout and the grace after it) is recorded as having no text (`error` for the last
    /// two), so that it is not tried again until it changes.
    private func extract(
        _ item: PendingAttachment, with extractor: any AttachmentTextExtractor
    ) async throws -> ExtractedText {
        let none = ExtractedText(source: "none", text: "")
        guard item.size <= configuration.maxAttachmentBytes, let url = readableURL(item.path) else { return none }
        let kind = item.kind
        let timeout = configuration.attachmentTimeout
        let hardLimit = timeout + configuration.attachmentGrace
        let qos = configuration.attachmentQoS
        let outcome = ExtractionOutcome()
        let result: ExtractedText? = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                outcome.begin(continuation)
                // A thread of its own for each file: an extractor that hangs keeps its thread (nothing can stop
                // it) and must not keep the next files, or the files of other vaults, waiting. The limits run from
                // the moment the extraction starts, not from the moment it was asked for.
                let thread = Thread { [outcome] in  // held until the file is read
                    let control = ExtractionControl(timeout: timeout)
                    guard outcome.start(control) else { return }  // cancelled before it started
                    // Weak: a watchdog of a file that was read long ago must not keep its outcome for the whole limit.
                    DispatchQueue.global(qos: qos).asyncAfter(deadline: .now() + hardLimit) { [weak outcome] in
                        outcome?.giveUp()
                    }
                    do {
                        outcome.finish(returning: try extractor.extractText(from: url, kind: kind, control: control))
                    } catch is CancellationError {
                        outcome.finish(throwing: CancellationError())
                    } catch {
                        outcome.finish(returning: nil, failed: true)
                    }
                }
                thread.name = "note62.index.extraction"
                thread.qualityOfService = QualityOfService(qos)
                thread.start()
            }
        } onCancel: {
            outcome.cancel()
        }
        if outcome.failed { return ExtractedText(source: "error", text: "") }
        return result ?? none
    }

    /// The file of an attachment, only when it is a regular file inside the vault: a link put in place of the file
    /// after the scan (to a file outside the vault) is not followed.
    private func readableURL(_ path: String) -> URL? {
        guard let url = try? vault.url(for: path),
            let type = try? FileManager.default.attributesOfItem(atPath: url.path)[.type] as? FileAttributeType,
            type == .typeRegular
        else { return nil }
        let root = vault.rootURL.resolvingSymlinksInPath().path
        guard url.resolvingSymlinksInPath().path.hasPrefix(root + "/") else { return nil }
        return url
    }
}

/// What the workers of one batch share: the next slice of chunks to take and the results.
private final class ConcurrentEmbedding: @unchecked Sendable {
    private let lock = NSLock()
    private var taken = 0
    private var cancelled = false
    private let count: Int
    private var stored: [Data?]

    init(count: Int, slices: Int) {
        self.count = slices
        stored = [Data?](repeating: nil, count: count)
    }

    /// The index of the next slice; nil when all are taken or the job was cancelled.
    func next() -> Int? {
        lock.withLock {
            guard !cancelled, taken < count else { return nil }
            taken += 1
            return taken - 1
        }
    }

    func store(_ vector: Data?, at position: Int) {
        lock.withLock { stored[position] = vector }
    }

    func cancel() { lock.withLock { cancelled = true } }

    var isCancelled: Bool { lock.withLock { cancelled } }

    var results: [Data?] { lock.withLock { stored } }
}
