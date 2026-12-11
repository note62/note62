import Foundation

/// The single delivery point of a ``VaultWatcher``: backends hand batches to it, it calls the consumer's
/// handler one batch at a time, in order, on its own serial queue.
///
/// ## Locking rules (all watcher backends follow them)
///
/// 1. **Handlers run with no VaultKit lock held.** `deliver` only enqueues; the handler is invoked from the
///    sink's serial queue after every lock has been released. So a handler may call `stop()` (or anything
///    else) without risk, and a slow handler never blocks a backend's event reading.
/// 2. **No operation waits for a handler.** `stop()` / `close()` only set state (and cancel timers or
///    streams); they never wait for a delivery in progress. Guarantee: once `stop()` has returned, no *new*
///    handler call starts (queued batches are dropped); a call already running may finish. A consumer that
///    must know the handler is idle has to synchronize on its own.
/// 3. **Lock order is fixed and acyclic:** owner watcher lock (``FallbackWatcher``, ``InotifyWatcher``)
///    → child watcher lock (the native or polling watcher it owns) → sink lock. The sink lock is a leaf: it
///    guards one field, is held for a few instructions and nothing else is acquired or called under it.
///    A child never calls its owner while holding its own lock; it only calls `sink.deliver`.
/// 4. **One sink per `VaultWatcher`.** A watcher that degrades to polling gives its poller *the same sink*
///    (`PollingWatcher.start(sharing:)`) instead of wrapping it, so there is no nested delivery and the
///    consumer sees one ordered stream. Only the owner of a sink closes it.
/// 5. Backend threads (FSEvents queue, inotify reader and worker, poll timer) take their watcher's lock only
///    to read or change its fields and release it before calling `deliver`, `start` or `stop` of anything.
final class ChangeSink: @unchecked Sendable {
    private let lock = NSLock()
    private let queue = DispatchQueue(label: "note62.vaultkit.delivery")
    private var handler: (@Sendable ([VaultChange]) -> Void)?

    init(_ handler: @escaping @Sendable ([VaultChange]) -> Void) {
        self.handler = handler
    }

    /// Queues a batch (duplicates removed, empty batches ignored). Never blocks on the handler.
    func deliver(_ changes: [VaultChange]) {
        let batch = changes.deduplicated()
        guard !batch.isEmpty, isOpen else { return }
        queue.async { [self] in
            lock.lock()
            let current = handler
            lock.unlock()
            current?(batch)
        }
    }

    /// Stops delivery: batches not yet handed to the handler are dropped. Does not wait.
    func close() {
        lock.lock()
        handler = nil
        lock.unlock()
    }

    private var isOpen: Bool {
        lock.lock()
        defer { lock.unlock() }
        return handler != nil
    }
}
