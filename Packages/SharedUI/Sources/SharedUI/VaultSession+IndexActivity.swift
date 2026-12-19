import Foundation
import IndexKit

// What the index is doing right now, for the status bar: the first run, the runs that follow changes on the disk
// (a folder copied into the vault) and the background work on top of the index. Everything that is reported
// from the indexer's tasks goes through a small gate here, so a vault with thousands of files does not make
// the interface redraw for every file.

/// How far the background work (vectors, text of attachments) is.
public struct EnrichmentProgress: Sendable, Hashable {
    /// What is still to do (chunks without a vector and attachments whose text was not read).
    public var remaining: Int
    /// The most there was to do during this run of the work, so `remaining` of `total` is a fraction.
    public var total: Int
    /// The attachments of `remaining` (images and PDFs whose text was not read yet).
    public var attachmentsRemaining: Int
    /// The most attachments there were to read during this run of the work.
    public var attachmentsTotal: Int

    public init(remaining: Int, total: Int, attachmentsRemaining: Int = 0, attachmentsTotal: Int = 0) {
        self.remaining = remaining
        self.total = total
        self.attachmentsRemaining = attachmentsRemaining
        self.attachmentsTotal = max(attachmentsTotal, attachmentsRemaining)
    }

    public var done: Int { max(0, total - remaining) }

    /// Only attachments are left (the notes are done): reading them can take minutes, and the status bar says so.
    public var isReadingAttachments: Bool { attachmentsRemaining > 0 && remaining == attachmentsRemaining }

    /// Attachments read during this run, of ``attachmentsTotal``.
    public var attachmentsDone: Int { max(0, attachmentsTotal - attachmentsRemaining) }
}

/// Hands the progress of the indexer over to the main actor: the newest value only (older ones that were not read
/// yet are dropped), each with a number, so a value that arrives late never replaces a newer one.
final class IndexProgressSink: @unchecked Sendable {
    typealias Entry = (number: Int, progress: IndexProgress?)

    let stream: AsyncStream<Entry>
    private let continuation: AsyncStream<Entry>.Continuation
    private let lock = NSLock()
    private var counter = 0
    /// Sees every value that is sent, before the sink drops the older ones (tests only; nil in the app).
    private let tap: (@Sendable (IndexProgress?) -> Void)?

    init(tap: (@Sendable (IndexProgress?) -> Void)? = nil) {
        self.tap = tap
        (stream, continuation) = AsyncStream.makeStream(of: Entry.self, bufferingPolicy: .bufferingNewest(1))
    }

    /// Returns the number given to the value.
    @discardableResult
    func send(_ progress: IndexProgress?) -> Int {
        let number = lock.withLock {
            counter += 1
            return counter
        }
        continuation.yield((number, progress))
        tap?(progress)
        return number
    }

    func finish() { continuation.finish() }
}

/// The observable state of the index work of one session.
@MainActor @Observable
final class IndexActivity {
    var progress: IndexProgress?
    var problems: [IndexIssue] = []
    var runFailure: String?
    var enrichment: EnrichmentProgress?
    /// The least time between two updates of the views, and between two refreshes of the lists the index fills
    /// (tasks, links, search) while the first run goes on. Tests make them short.
    @ObservationIgnored var interval: Duration = .milliseconds(250)
    @ObservationIgnored var refreshInterval: TimeInterval = 3
    @ObservationIgnored var lastRefresh = Date.distantPast
    @ObservationIgnored var appliedNumber = 0
    @ObservationIgnored var progressTap: (@Sendable (IndexProgress?) -> Void)?
    @ObservationIgnored var sink: IndexProgressSink?
    @ObservationIgnored var consumer: Task<Void, Never>?
}

extension VaultSession {
    var activity: IndexActivity { enrichmentJob.indexActivity }

    /// Stops the background work on top of the index and the delivery of its progress (the session stops).
    func stopIndexWork() {
        stopEnrichment()
        stopProgressConsumer()
    }

    /// The progress of the indexer's run in progress (the first one, or one for changes on the disk); nil when it
    /// is idle.
    public var indexProgress: IndexProgress? { activity.progress }

    /// Files that could not be indexed (unreadable, not UTF-8, links): the rest of the vault is indexed anyway.
    public var indexProblems: [IndexIssue] { activity.problems }

    /// Why the last run for changes on the disk failed; nil when it did not (the first run reports `.failed`).
    public var indexRunFailure: String? { activity.runFailure }

    /// The background work on top of the index (vectors, text of attachments); nil when it has nothing to do.
    public var enrichmentProgress: EnrichmentProgress? { activity.enrichment }

    /// The index is being filled: the first run, or a run for changes on the disk. Searches and lists show what is
    /// done so far and say that more is coming.
    public var isIndexing: Bool { indexState == .building || activity.progress != nil }

    /// The least time between two updates of the progress (tests).
    func setIndexProgressInterval(_ interval: Duration, refresh: TimeInterval) {
        activity.interval = interval
        activity.refreshInterval = refresh
    }

    func startProgressConsumer() -> IndexProgressSink {
        stopProgressConsumer()
        let sink = IndexProgressSink(tap: activity.progressTap)
        // A new sink counts from one again; the numbering and the progress of the one it replaces would reject
        // everything it sends (the run would look unfinished for good).
        activity.appliedNumber = 0
        activity.progress = nil
        activity.sink = sink
        activity.consumer = Task { [weak self] in
            for await entry in sink.stream {
                guard let self, !Task.isCancelled else { return }
                applyIndexProgress(entry.progress, number: entry.number)
                try? await Task.sleep(for: activity.interval)
            }
        }
        return sink
    }

    func stopProgressConsumer() {
        activity.consumer?.cancel()
        activity.consumer = nil
        activity.sink?.finish()
        activity.sink = nil
    }

    /// A value is dropped when a newer one was applied already. While the first run writes notes, the lists that
    /// read the index (tasks, backlinks, search) are refreshed every few seconds from what is done so far.
    func applyIndexProgress(_ progress: IndexProgress?, number: Int) {
        guard number > activity.appliedNumber else { return }
        activity.appliedNumber = number
        if activity.progress != progress { activity.progress = progress }
        guard let progress, progress.phase == .writing, progress.processed > 0 else { return }
        let now = Date()
        if now.timeIntervalSince(activity.lastRefresh) >= activity.refreshInterval {
            activity.lastRefresh = now
            indexRevision += 1
        }
    }

    /// The run is over: the progress goes at once, whatever the gate still holds.
    func finishIndexProgress() {
        guard let sink = activity.sink else {
            activity.progress = nil
            return
        }
        applyIndexProgress(nil, number: sink.send(nil))
    }

    /// Reads the files that could not be indexed (a short query).
    func refreshIndexProblems(index: VaultIndex) async {
        let found = (try? await index.issues()) ?? []
        if found != activity.problems { activity.problems = found }
    }
}
