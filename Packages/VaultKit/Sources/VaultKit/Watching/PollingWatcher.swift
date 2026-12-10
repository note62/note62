import Foundation

/// Delivers batches to the consumer's handler until closed.
///
/// The handler runs under a recursive lock, so `close()` from another thread waits for a delivery that is in
/// progress (after `close()` returns the handler never starts again), while `close()` from inside the handler
/// itself (the consumer calling `stop()`) does not deadlock.
final class ChangeSink: @unchecked Sendable {
    private let lock = NSRecursiveLock()
    private var handler: (@Sendable ([VaultChange]) -> Void)?

    init(_ handler: @escaping @Sendable ([VaultChange]) -> Void) {
        self.handler = handler
    }

    func deliver(_ changes: [VaultChange]) {
        let batch = changes.deduplicated()
        guard !batch.isEmpty else { return }
        lock.lock()
        defer { lock.unlock() }
        handler?(batch)
    }

    func close() {
        lock.lock()
        handler = nil
        lock.unlock()
    }
}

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

    private let vault: Vault
    private let interval: TimeInterval
    private let queue = DispatchQueue(label: "note62.vaultkit.polling")
    private let lock = NSLock()
    private var timer: DispatchSourceTimer?
    private var sink: ChangeSink?
    private var snapshot: [String: Stamp] = [:]
    private var scanFailed = false

    private let tolerateMissingRoot: Bool

    /// - Parameter tolerateMissingRoot: start even when the vault folder cannot be scanned now (it was just
    ///   renamed or replaced); `rescan` is reported when it becomes readable again. Without it `start` throws.
    init(vault: Vault, interval: TimeInterval, tolerateMissingRoot: Bool = false) {
        self.vault = vault
        self.interval = max(interval, 0.01)
        self.tolerateMissingRoot = tolerateMissingRoot
    }

    func start(_ handler: @escaping @Sendable ([VaultChange]) -> Void) throws {
        lock.lock()
        defer { lock.unlock() }
        guard timer == nil else { return }
        if tolerateMissingRoot {
            let taken = try? takeSnapshot()
            snapshot = taken ?? [:]
            scanFailed = taken == nil
        } else {
            snapshot = try takeSnapshot()
            scanFailed = false
        }
        let sink = ChangeSink(handler)
        self.sink = sink
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + interval, repeating: interval)
        timer.setEventHandler { [weak self] in self?.poll(sink) }
        self.timer = timer
        timer.resume()
    }

    func stop() {
        // Only capture and clear state under the lock; `close()` may wait for a callback that itself calls
        // `stop()`, so it must run after the lock is released (lock order: never hold a watcher lock while
        // waiting on the sink).
        lock.lock()
        let currentTimer = timer
        let currentSink = sink
        timer = nil
        sink = nil
        lock.unlock()
        currentTimer?.cancel()
        currentSink?.close()
    }

    private func poll(_ sink: ChangeSink) {
        let current: [String: Stamp]
        do {
            current = try takeSnapshot()
        } catch {
            if !scanFailed { sink.deliver([.rescan]) }
            scanFailed = true
            return
        }
        let recovered = scanFailed
        scanFailed = false
        let changes = Self.diff(old: snapshot, new: current)
        snapshot = current
        sink.deliver(recovered ? [.rescan] + changes : changes)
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
