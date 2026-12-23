import Foundation

/// Portable fallback: scans the vault every `interval` seconds and reports the differences.
///
/// A renamed folder shows up as one removed and one created folder, which is exactly the
/// ``VaultChange/subtreeChanged(_:)`` contract. Costs a full walk per interval, so it is meant as a
/// backup, not as the preferred backend.
///
/// A walk is not atomic: when it runs during a move, it can see the file at both paths (or at neither).
/// Reporting such a torn snapshot would split the move into two batches. So a scan that differs from the
/// baseline is repeated until two consecutive scans agree, and only that stable snapshot is diffed and
/// delivered, as one batch. The repetition is bounded (``maxVerificationScans``): under constant writes the
/// latest snapshot is delivered after that many extra scans instead of waiting forever. A quiet vault pays
/// one scan per interval, as before.
final class PollingWatcher: VaultWatcher, @unchecked Sendable {
    struct Stamp: Equatable {
        var isDirectory: Bool
        var size: Int64
        var modified: Date?
        var identity: String
        /// The arrival of the content may change neither size nor time.
        var isDownloaded = true
    }

    /// Everything that belongs to one `start`...`stop` period. A timer callback that is still running when
    /// the watcher is stopped and started again keeps working on *its own* run, never on the new one, and
    /// drops its result once the run is cancelled (so a stale scan cannot overwrite the new baseline).
    final class Run: @unchecked Sendable {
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

        var isCancelled: Bool {
            lock.lock()
            defer { lock.unlock() }
            return cancelled
        }

        func currentSnapshot() -> [String: Stamp] {
            lock.lock()
            defer { lock.unlock() }
            return snapshot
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

    /// Upper bound of extra scans per poll while the vault keeps changing.
    static let maxVerificationScans = 4

    /// Produces one (non-atomic) snapshot of the vault; replaced in tests to simulate a moving file system.
    typealias Scanner = @Sendable () throws -> [String: Stamp]

    private let vault: Vault
    private let scanner: Scanner?
    private let interval: TimeInterval
    private let queue = DispatchQueue(label: "note62.vaultkit.polling")
    private let lock = NSLock()
    private var run: Run?

    private let tolerateMissingRoot: Bool

    /// - Parameter tolerateMissingRoot: start even when the vault folder cannot be scanned now (it was just
    ///   renamed or replaced); `rescan` is reported when it becomes readable again. Without it `start` throws.
    init(
        vault: Vault, interval: TimeInterval, tolerateMissingRoot: Bool = false, scanner: Scanner? = nil
    ) {
        self.vault = vault
        self.scanner = scanner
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
            let taken = try? scan()
            snapshot = taken ?? [:]
            failed = taken == nil
            // The vault cannot be read right now (deleted, moved, replaced): tell the consumer at once.
            if failed { sink.deliver([.rescan]) }
        } else {
            snapshot = try scan()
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

    /// Runs one poll cycle now on the current run (for tests, which drive the cycles without the timer).
    func pollNow() {
        lock.lock()
        let current = run
        lock.unlock()
        if let current { poll(current) }
    }

    private func poll(_ run: Run) {
        let scanned = stableScan(for: run)  // slow part, outside every lock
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

    /// Scans, and while the result differs from the run's baseline scans again until two consecutive scans
    /// agree (at most ``maxVerificationScans`` extra scans). `nil` when the first scan fails; a failing
    /// verification scan keeps the last good snapshot.
    private func stableScan(for run: Run) -> [String: Stamp]? {
        guard var latest = try? scan() else { return nil }
        let baseline = run.currentSnapshot()
        var verifications = 0
        while latest != baseline, verifications < Self.maxVerificationScans, !run.isCancelled {
            verifications += 1
            guard let next = try? scan() else { break }
            if next == latest { break }
            latest = next
        }
        return latest
    }

    private func scan() throws -> [String: Stamp] {
        try scanner?() ?? takeSnapshot()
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
                modified: node.kind == .file ? node.modified : nil, identity: node.kind == .file ? identity : "",
                isDownloaded: node.isDownloaded)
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
