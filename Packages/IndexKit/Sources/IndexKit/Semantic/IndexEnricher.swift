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
    /// Called on a thread of its own, one file at a time.
    ///
    /// - Parameters:
    ///   - kind: `image` or `pdf` (``IndexedAttachment/kind``).
    ///   - control: tells when to stop (the job was cancelled, or the file took too long); an extractor looks at it
    ///     between pages and throws `CancellationError` when cancelled.
    /// - Returns: nil for a file that cannot be read as that kind.
    func extractText(from url: URL, kind: String, control: ExtractionControl) throws -> ExtractedText?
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

    private func readAttachments(
        with extractor: any AttachmentTextExtractor, report: inout EnrichmentReport
    ) async throws {
        let removed = try await index.write { db -> Int in
            try Self.settleMarks(db: db)
            return try IndexWriter.removeUnusedAttachmentText(db: db)
        }
        report.attachmentTextsRemoved += removed
        // The text that no note uses any more (a note was locked) must not stay in the free pages of the files.
        if removed > 0 { try await index.scrub() }
        var after = ""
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
                try await readOne(item, with: extractor)
                report.attachmentsRead += 1
            }
            await Task.yield()
        }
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
        let outcome = ExtractionOutcome()
        let result: ExtractedText? = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                outcome.begin(continuation)
                // A thread of its own for each file: an extractor that hangs keeps its thread (nothing can stop
                // it) and must not keep the next files, or the files of other vaults, waiting. The limits run from
                // the moment the extraction starts, not from the moment it was asked for.
                let thread = Thread {
                    let control = ExtractionControl(timeout: timeout)
                    guard outcome.start(control) else { return }  // cancelled before it started
                    // Weak: a watchdog of a file that was read long ago must not keep its outcome for the whole limit.
                    DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + hardLimit) { [weak outcome] in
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
                thread.qualityOfService = .utility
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

/// The answer of one extraction, given once by whoever comes first: the extractor, the hard limit or a cancellation.
/// The answer is kept until the continuation is registered, so one that comes before it is not lost.
final class ExtractionOutcome: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<ExtractedText?, Error>?
    /// The answer that is waiting for a continuation; gone once it is delivered (the text of a file is not kept).
    private var answer: Result<ExtractedText?, Error>?
    private var done = false
    private var control: ExtractionControl?
    private var gaveUp = false

    /// True when the file could not be read (the extractor threw, or did not come back in time).
    var failed: Bool { lock.withLock { gaveUp } }

    /// Whether an answer (the text of a file) is still kept; false once it was delivered.
    var holdsAnswer: Bool { lock.withLock { answer != nil } }

    /// Whether a continuation waits for the answer.
    var isWaiting: Bool { lock.withLock { continuation != nil } }

    func begin(_ continuation: CheckedContinuation<ExtractedText?, Error>) {
        let ready = lock.withLock { () -> Result<ExtractedText?, Error>? in
            guard let ready = answer else {
                self.continuation = continuation
                return nil
            }
            answer = nil
            return ready
        }
        if let ready { continuation.resume(with: ready) }
    }

    /// Called by the thread of the extraction when it starts. False when the answer is already given (the job was
    /// cancelled before the thread ran): the extractor is not called then.
    func start(_ control: ExtractionControl) -> Bool {
        lock.withLock {
            guard !done else { return false }
            self.control = control
            return true
        }
    }

    func finish(returning value: ExtractedText?, failed: Bool = false) {
        settle(.success(value), failed: failed)
    }

    func finish(throwing error: Error) {
        settle(.failure(error), failed: false)
    }

    /// The job was cancelled: the answer is given first and only then is the extractor told to stop, so what it
    /// does on being told (it throws `CancellationError`) cannot change the answer.
    func cancel() {
        finish(throwing: CancellationError())
        lock.withLock { control }?.cancel()
    }

    /// The hard limit passed: the answer is "failed" first, then the extractor is told to stop (see ``cancel()``).
    func giveUp() {
        finish(returning: nil, failed: true)
        lock.withLock { control }?.cancel()
    }

    private func settle(_ new: Result<ExtractedText?, Error>, failed: Bool) {
        let waiting = lock.withLock { () -> CheckedContinuation<ExtractedText?, Error>? in
            guard !done else { return nil }
            done = true
            gaveUp = failed
            guard let waiting = continuation else {
                answer = new  // delivered by `begin`
                return nil
            }
            continuation = nil
            return waiting
        }
        waiting?.resume(with: new)
    }
}
