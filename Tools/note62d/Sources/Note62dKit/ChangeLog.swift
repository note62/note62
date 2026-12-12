import Foundation

/// The changes of the vault, for the `changes` and `notify` extensions (docs/13): the writes made through the
/// WebDAV endpoint and what the watcher of the vault sees (another program writing into the folder). Where the
/// watcher may have lost events (`rescan`) the log forgets everything, so every older cursor gets `reset`. A client
/// that keeps a cursor asks what changed since, instead of listing the whole vault; a cursor from before the log
/// (it is bounded) or from another run of the server gets `reset`, which means "list everything".
///
/// A cursor is `<epoch>:<number>`. The epoch is new for every run, so a restart (which forgets the log) is seen.
actor ChangeLog {
    struct Change: Sendable, Equatable {
        var number: Int
        var path: String
    }

    struct Answer: Sendable, Equatable {
        var cursor: String
        var paths: [String]
        /// The client cannot rely on `paths`: it has to look at the whole vault.
        var reset: Bool
    }

    private let epoch = UUID().uuidString.lowercased()
    private let limit: Int
    private var changes: [Change] = []
    private var last = 0
    /// False once the vault is no longer followed (indexing failed and the watcher stopped): later changes of the
    /// files are not recorded, so no answer may claim to be complete.
    private var monitoring = true
    private var listeners: [UUID: AsyncStream<String>.Continuation] = [:]
    /// The version (ETag) a path had right after our own write. The watcher reports that write too; a report that
    /// arrives within seconds and finds the path as we left it is the echo of our write, not a change of its own.
    /// A mark is used up by the first report (whether it matches or not) and expires, so it can never hide a later
    /// change by someone else.
    private var own: [String: (etag: String, expires: Date)] = [:]
    static let echoWindow: TimeInterval = 5

    init(limit: Int = 10_000) {
        self.limit = limit
    }

    var cursor: String { "\(epoch):\(last)" }

    /// Records a write made through WebDAV: `paths` with the version each has now (nil: it is gone, which is never
    /// taken for an echo, because a deletion carries no version to compare).
    func recordOwn(_ marks: [(path: String, etag: String?)], now: Date = Date()) {
        if own.count > limit { own.removeAll() }
        for mark in marks {
            if let etag = mark.etag {
                own[mark.path] = (etag, now.addingTimeInterval(Self.echoWindow))
            } else {
                own[mark.path] = nil
            }
        }
        record(marks.map(\.path))
    }

    /// Is the report of the watcher about a path just the echo of our own write? Uses up the mark. Only a file that
    /// is still exactly as we left it counts; a deletion, a folder or any other report is a change.
    func isEcho(path: String, etag: String?, now: Date = Date()) -> Bool {
        guard let mark = own.removeValue(forKey: path) else { return false }
        guard let etag, mark.expires >= now else { return false }
        return mark.etag == etag
    }

    /// The watcher may have lost events: forget the log, so that every cursor given out so far gets `reset`.
    func invalidate() {
        changes.removeAll()
        own.removeAll()
        last += 1
        let current = cursor
        for continuation in listeners.values { continuation.yield(current) }
    }

    /// The vault is not followed any more (the watcher was stopped after a failure): every cursor, also one given
    /// out later, gets `reset` from now on, so a client lists the vault instead of trusting a log with gaps.
    func stopMonitoring() {
        monitoring = false
        invalidate()
    }

    /// Records that `paths` changed (a folder path stands for everything below it).
    func record(_ paths: [String]) {
        guard !paths.isEmpty else { return }
        for path in paths {
            last += 1
            changes.append(Change(number: last, path: path))
        }
        if changes.count > limit { changes.removeFirst(changes.count - limit) }
        let current = cursor
        for continuation in listeners.values { continuation.yield(current) }
    }

    /// What changed since `cursor` (nil: since the beginning, which cannot be told: a reset).
    func changes(since cursor: String?) -> Answer {
        let now = self.cursor
        guard monitoring, let cursor, let (theirEpoch, number) = Self.parse(cursor), theirEpoch == epoch,
            number <= last, number >= (changes.first?.number ?? last + 1) - 1
        else { return Answer(cursor: now, paths: [], reset: true) }
        var seen = Set<String>()
        let paths = changes.filter { $0.number > number }.map(\.path).filter { seen.insert($0).inserted }
        return Answer(cursor: now, paths: paths, reset: false)
    }

    /// A stream of cursors, one for every recording, for the WebSocket. Ends when the consumer stops.
    func subscribe() -> AsyncStream<String> {
        let id = UUID()
        let (stream, continuation) = AsyncStream<String>.makeStream(bufferingPolicy: .bufferingNewest(1))
        listeners[id] = continuation
        continuation.onTermination = { [weak self] _ in
            Task { await self?.unsubscribe(id) }
        }
        return stream
    }

    private func unsubscribe(_ id: UUID) {
        listeners[id] = nil
    }

    static func parse(_ cursor: String) -> (String, Int)? {
        let parts = cursor.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
        guard parts.count == 2, let number = Int(parts[1]), number >= 0 else { return nil }
        return (String(parts[0]), number)
    }
}
