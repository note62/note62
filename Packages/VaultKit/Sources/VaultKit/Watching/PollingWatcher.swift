import Foundation

/// Portable fallback: scans the vault every `interval` seconds and reports the differences.
///
/// A renamed folder shows up as one removed and one created folder, which is exactly the
/// ``VaultChange/subtreeChanged(_:)`` contract. Costs a full walk per interval, so it is meant as a
/// backup, not as the preferred backend.
final class PollingWatcher: VaultWatcher, @unchecked Sendable {
    private struct Stamp: Equatable {
        var isDirectory: Bool
        var size: Int64
        var modified: Date?
        var identity: String
    }

    /// Everything that belongs to one `start`...`stop` period. A timer callback that is still running when
    /// the watcher is stopped and started again keeps working on *its own* run, never on the new one, and
    /// drops its result once the run is cancelled (so a stale scan cannot overwrite the new baseline).
    private final class Run: @unchecked Sendable {
        let sink: ChangeSink
        let ownsSink: Bool
        private let lock = NSLock()
        private var cancelled = false
        var snapshot: [String: Stamp]
        var scanFailed: Bool
        var timer: DispatchSourceTimer?

        init(sink: ChangeSink, ownsSink: Bool, snapshot: [String: Stamp], scanFailed: Bool) {
            self.sink = sink
            self.ownsSink = ownsSink
            self.snapshot = snapshot
            self.scanFailed = scanFailed
        }

        /// Runs `body` (which may change `snapshot` / `scanFailed` and deliver) unless the run was cancelled.
        func commit(_ body: () -> Void) {
            lock.lock()
            defer { lock.unlock() }
            if !cancelled { body() }
        }

        func cancel() {
            lock.lock()
            cancelled = true
            let current = timer
            timer = nil
            lock.unlock()
            current?.cancel()
            if ownsSink { sink.close() }
        }
    }

    private let vault: Vault
    private let interval: TimeInterval
    private let queue = DispatchQueue(label: "note62.vaultkit.polling")
    private let lock = NSLock()
    private var run: Run?

    private let tolerateMissingRoot: Bool

    /// - Parameter tolerateMissingRoot: start even when the vault folder cannot be scanned now (it was just
    ///   renamed or replaced); `rescan` is reported when it becomes readable again. Without it `start` throws.
    init(vault: Vault, interval: TimeInterval, tolerateMissingRoot: Bool = false) {
        self.vault = vault
        self.interval = max(interval, 0.01)
        self.tolerateMissingRoot = tolerateMissingRoot
    }

    deinit { stop() }

    func start(_ handler: @escaping @Sendable ([VaultChange]) -> Void) throws {
        try start(sink: ChangeSink(handler), ownsSink: true)
    }

    /// Starts polling into a sink that belongs to someone else (the inotify watcher after degrading). Its
    /// `stop()` then leaves the sink open.
    func start(sharing sink: ChangeSink) throws {
        try start(sink: sink, ownsSink: false)
    }

    private func start(sink: ChangeSink, ownsSink: Bool) throws {
        lock.lock()
        defer { lock.unlock() }
        guard run == nil else { return }
        let snapshot: [String: Stamp]
        var failed = false
        if tolerateMissingRoot {
            let taken = try? takeSnapshot()
            snapshot = taken ?? [:]
            failed = taken == nil
            // The vault cannot be read right now (deleted, moved, replaced): tell the consumer at once.
            if failed { sink.deliver([.rescan]) }
        } else {
            snapshot = try takeSnapshot()
        }
        let newRun = Run(sink: sink, ownsSink: ownsSink, snapshot: snapshot, scanFailed: failed)
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + interval, repeating: interval)
        timer.setEventHandler { [weak self, newRun] in self?.poll(newRun) }
        newRun.timer = timer
        run = newRun
        timer.resume()
    }

    func stop() {
        // `stop()` only flips state; nothing here waits for a running handler (see ``ChangeSink``).
        lock.lock()
        let current = run
        run = nil
        lock.unlock()
        current?.cancel()
    }

    private func poll(_ run: Run) {
        let scanned = try? takeSnapshot()  // slow part, outside every lock
        run.commit {
            guard let current = scanned else {
                if !run.scanFailed { run.sink.deliver([.rescan]) }
                run.scanFailed = true
                return
            }
            let recovered = run.scanFailed
            run.scanFailed = false
            let changes = Self.diff(old: run.snapshot, new: current)
            run.snapshot = current
            run.sink.deliver(recovered ? [.rescan] + changes : changes)
        }
    }

    private func takeSnapshot() throws -> [String: Stamp] {
        let tree = try vault.scan()
        var result: [String: Stamp] = [:]
        func visit(_ node: VaultNode) {
            guard !node.path.isEmpty else { return children(of: node) }
            let attributes = try? FileManager.default.attributesOfItem(
                atPath: vault.rootURL.path + "/" + node.path)
            let device = (attributes?[.systemNumber] as? NSNumber)?.stringValue ?? ""
            let inode = (attributes?[.systemFileNumber] as? NSNumber)?.stringValue ?? ""
            let identity = device + "-" + inode
            result[node.path] = Stamp(
                isDirectory: node.kind == .directory, size: node.size,
                modified: node.kind == .file ? node.modified : nil, identity: node.kind == .file ? identity : "")
            children(of: node)
        }
        func children(of node: VaultNode) { node.children.forEach(visit) }
        if let root = tree.root { visit(root) }
        return result
    }

    private static func diff(old: [String: Stamp], new: [String: Stamp]) -> [VaultChange] {
        var changes: [VaultChange] = []
        var subtrees: [String] = []
        for (path, stamp) in new where old[path]?.isDirectory != stamp.isDirectory && stamp.isDirectory {
            subtrees.append(path)
        }
        for (path, stamp) in old where new[path]?.isDirectory != stamp.isDirectory && stamp.isDirectory {
            subtrees.append(path)
        }
        // A folder whose own ancestor is already reported is covered by that report.
        let reported = subtrees.filter { path in
            !subtrees.contains { $0 != path && VaultPath.isDescendant(path, of: $0) }
        }
        changes += reported.sorted().map { .subtreeChanged($0) }
        for path in Set(old.keys).union(new.keys).sorted() where old[path] != new[path] {
            let isCovered = reported.contains { path != $0 && VaultPath.isDescendant(path, of: $0) }
            let directoryOnly = (old[path]?.isDirectory ?? true) && (new[path]?.isDirectory ?? true)
            if !isCovered && !directoryOnly { changes.append(.changed(path)) }
        }
        return changes
    }
}
