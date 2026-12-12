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
    private var listeners: [UUID: AsyncStream<String>.Continuation] = [:]
    /// The version (ETag, nil for "gone") a path had right after our own write: the watcher reports that write too,
    /// and when the path is still as we left it the report is not a change of its own.
    private var own: [String: String?] = [:]

    init(limit: Int = 10_000) {
        self.limit = limit
    }

    var cursor: String { "\(epoch):\(last)" }

    /// Records a write made through WebDAV: `paths` with the version each has now (nil: it is gone).
    func recordOwn(_ marks: [(path: String, etag: String?)]) {
        if own.count > limit { own.removeAll() }
        for mark in marks { own[mark.path] = .some(mark.etag) }
        record(marks.map(\.path))
    }

    /// Is the report of the watcher about a path just the echo of our own write (the path still has the version we
    /// left)? The mark stays: the watcher may report one write several times.
    func isEcho(path: String, etag: String?) -> Bool {
        guard let mark = own[path] else { return false }
        return mark == etag
    }

    /// The watcher may have lost events: forget the log, so that every cursor given out so far gets `reset`.
    func invalidate() {
        changes.removeAll()
        own.removeAll()
        last += 1
        let current = cursor
        for continuation in listeners.values { continuation.yield(current) }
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
        guard let cursor, let (theirEpoch, number) = Self.parse(cursor), theirEpoch == epoch,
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
