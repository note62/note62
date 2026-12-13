import Foundation
import SyncKit

/// What one finished synchronization run brought from the server into the vault: the paths that were downloaded,
/// merged, moved or deleted on this device because the server's side changed.
public struct SyncPull: Sendable, Equatable {
    public var paths: [String]
    /// The saved state was lost, so the run compared everything by content: more may have changed than `paths` lists.
    public var wasReset: Bool
    /// What the run did on the server: the local edits it uploaded, the renames and deletions it passed on, and the
    /// merged and conflicting files it wrote there (a copy of the vault made earlier, as a remote agent's is, lacks
    /// all of it). It is not what came from the server, so no card of changes lists it.
    public var uploaded: [String]

    public init(paths: [String], wasReset: Bool = false, uploaded: [String] = []) {
        self.paths = paths
        self.wasReset = wasReset
        self.uploaded = uploaded
    }

    public init(_ report: SyncReport) {
        // A rename made here and passed on to the server is the person's own work, not something that came from it.
        let moves = report.moved.filter { !$0.wasUploaded }
        var paths = report.downloaded + report.merged + report.deletedLocal + moves.map(\.to)
        paths += moves.map(\.from) + report.conflicts.map(\.copyPath)
        var seen = Set<String>()
        self.init(
            paths: paths.filter { seen.insert($0).inserted }, wasReset: report.stateWasReset,
            uploaded: Self.sent(report))
    }

    private static func sent(_ report: SyncReport) -> [String] {
        let uploadedMoves = report.moved.filter(\.wasUploaded)
        let all =
            report.uploaded + report.deletedRemote + uploadedMoves.flatMap { [$0.from, $0.to] } + report.merged
            + report.conflicts.map(\.path)
        var seen = Set<String>()
        return all.filter { seen.insert($0).inserted }
    }

    public var isEmpty: Bool { paths.isEmpty && !wasReset }
}

/// Tells who listens how each synchronization run of a vault ended (every window of the vault may listen). The panel
/// of a remote agent uses it to learn what the agent changed on the server: the changes come into the vault with the
/// synchronization, not through the connection to the agent.
public final class SyncReportFeed: @unchecked Sendable {
    private let lock = NSLock()
    private var listeners: [UUID: AsyncStream<SyncPull>.Continuation] = [:]
    private var history: [SyncReport] = []
    private var count = 0

    public init() {}

    /// The runs that end from now on.
    public func stream() -> AsyncStream<SyncPull> {
        let id = UUID()
        let (stream, continuation) = AsyncStream<SyncPull>.makeStream(bufferingPolicy: .unbounded)
        lock.withLock { listeners[id] = continuation }
        continuation.onTermination = { [weak self] _ in self?.lock.withLock { self?.listeners[id] = nil } }
        return stream
    }

    /// A run ended successfully (also one that found nothing: the listener counts the runs).
    public func publish(_ report: SyncReport) {
        lock.withLock {
            history.append(report)
            if history.count > 8 { history.removeFirst() }
            count += 1
        }
        publish(SyncPull(report))
    }

    /// How many reports were published so far.
    var publishedCount: Int { lock.withLock { count } }

    /// The reports published after the first `count` ones (the newest 8 at most).
    func reports(after earlier: Int) -> [SyncReport] {
        lock.withLock {
            let fresh = max(0, count - earlier)
            return Array(history.suffix(min(fresh, history.count)))
        }
    }

    public func publish(_ pull: SyncPull) {
        let all = lock.withLock { Array(listeners.values) }
        for listener in all { listener.yield(pull) }
    }
}
