import Foundation

/// The changes made through the WebDAV endpoint, for the `changes` and `notify` extensions (docs/13). A client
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

    init(limit: Int = 10_000) {
        self.limit = limit
    }

    var cursor: String { "\(epoch):\(last)" }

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
