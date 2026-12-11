import Foundation

/// A change reported by a ``VaultWatcher``. Paths are relative to the vault root and never point into
/// ignored items or `.note62/`.
///
/// Events say **where to look**, not what happened: the consumer re-checks the disk. That keeps the
/// protocol the same across FSEvents, inotify and polling, and makes lost or reordered events harmless.
public enum VaultChange: Sendable, Hashable {
    /// One path was created, modified, removed or moved. Re-stat it: a regular file is (re)read, anything
    /// else (missing, symbolic link, folder, other type) means "no note at this path any more".
    case changed(String)
    /// A folder was created, removed or moved (moved in, out, or renamed). Everything below the path,
    /// including the path itself, may have changed: rescan it with ``Vault/scan(subtree:verifyNotes:)``
    /// and drop records of anything that is no longer there. Both the old and the new path are reported
    /// for a rename.
    case subtreeChanged(String)
    /// Events may have been lost (kernel queue overflow, dropped events, root replaced). Compare the whole
    /// vault with your records. Never ignore this: it is the only signal that something was missed.
    case rescan
}

/// Watches a vault folder for changes.
///
/// `start` returns only after the watching is armed, so a consumer that starts the watcher **before** its
/// initial scan cannot miss a change made during start-up (it may see a change twice, which is harmless).
/// The handler is called on an internal serial queue, in batches, with duplicates inside a batch removed.
/// Symbolic links are not followed.
public protocol VaultWatcher: AnyObject, Sendable {
    /// Starts watching. Calling it again while running has no effect.
    /// - Throws: when the platform cannot watch the folder (e.g. the inotify watch limit is exhausted).
    func start(_ handler: @escaping @Sendable ([VaultChange]) -> Void) throws
    /// Stops watching. Never waits and may be called from the handler. After it returns no new handler call
    /// starts (queued batches are dropped); a call that is already running may still finish.
    func stop()
}

extension VaultWatcher {
    /// Starts the watcher and delivers the batches as an `AsyncStream`; ending the stream stops it.
    public func startStream() throws -> AsyncStream<[VaultChange]> {
        let (stream, continuation) = AsyncStream<[VaultChange]>.makeStream(bufferingPolicy: .unbounded)
        try start { continuation.yield($0) }
        // Stopping (or releasing) the watcher ends the stream, so `for await` loops terminate.
        (self as? WatcherHandle)?.onStop { continuation.finish() }
        // Weak: the stream must not keep the watcher alive (see ``WatcherHandle``). Keep the watcher referenced
        // for as long as you iterate; releasing it ends the stream.
        continuation.onTermination = { [weak self] _ in self?.stop() }
        return stream
    }
}

/// Which implementation ``Vault/makeWatcher(backend:)`` creates.
public enum VaultWatchBackend: Sendable, Equatable {
    /// FSEvents on macOS, inotify on Linux, polling elsewhere and whenever the native one cannot start.
    case automatic
    /// Periodic comparison of the whole tree; works everywhere, costs a scan per interval.
    case polling(interval: TimeInterval)
}

extension Vault {
    /// Creates a watcher for this vault (not started yet).
    public func makeWatcher(backend: VaultWatchBackend = .automatic) -> any VaultWatcher {
        switch backend {
        case .polling(let interval):
            return WatcherHandle(engine: PollingWatcher(vault: self, interval: interval))
        case .automatic:
            return WatcherHandle(engine: FallbackWatcher(vault: self))
        }
    }
}

/// The object the caller owns. Threads, timers and streams belong to the *engine* behind it and never refer to
/// the handle, so when the caller drops the handle without `stop()` its `deinit` stops the engine: the reader
/// thread ends, descriptors are closed, timers and streams are released.
final class WatcherHandle: VaultWatcher, @unchecked Sendable {
    /// The backend (internal; tests look at it to see that it is released).
    let engine: any VaultWatcher

    init(engine: any VaultWatcher) {
        self.engine = engine
    }

    func start(_ handler: @escaping @Sendable ([VaultChange]) -> Void) throws {
        try engine.start(handler)
    }

    func stop() {
        engine.stop()
        notifyStopped()
    }

    deinit {
        engine.stop()
        notifyStopped()
    }

    private let observerLock = NSLock()
    private var stopObservers: [@Sendable () -> Void] = []

    /// Calls `observer` once when the watcher is stopped or released (used to finish `startStream()`).
    func onStop(_ observer: @escaping @Sendable () -> Void) {
        observerLock.lock()
        stopObservers.append(observer)
        observerLock.unlock()
    }

    private func notifyStopped() {
        observerLock.lock()
        let observers = stopObservers
        stopObservers = []
        observerLock.unlock()
        for observer in observers { observer() }
    }
}

/// Native watcher when available, otherwise (or when it cannot start) polling.
final class FallbackWatcher: VaultWatcher, @unchecked Sendable {
    private let vault: Vault
    private let lock = NSLock()
    private var active: (any VaultWatcher)?

    init(vault: Vault) {
        self.vault = vault
    }

    func start(_ handler: @escaping @Sendable ([VaultChange]) -> Void) throws {
        lock.lock()
        defer { lock.unlock() }
        guard active == nil else { return }
        #if os(macOS)
        let native: (any VaultWatcher)? = FSEventsWatcher(vault: vault)
        #elseif os(Linux)
        let native: (any VaultWatcher)? = InotifyWatcher(vault: vault)
        #else
        let native: (any VaultWatcher)? = nil
        #endif
        if let native {
            do {
                try native.start(handler)
                active = native
                return
            } catch {
                native.stop()
            }
        }
        let polling = PollingWatcher(vault: vault, interval: 2, tolerateMissingRoot: true)
        try polling.start(handler)
        active = polling
    }

    func stop() {
        lock.lock()
        let watcher = active
        active = nil
        lock.unlock()
        watcher?.stop()
    }
}

extension Array where Element == VaultChange {
    /// Removes duplicates, keeping the first occurrence of each change.
    func deduplicated() -> [VaultChange] {
        var seen = Set<VaultChange>()
        return filter { seen.insert($0).inserted }
    }
}
