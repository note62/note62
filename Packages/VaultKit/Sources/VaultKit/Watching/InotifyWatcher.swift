#if os(Linux)
import Foundation
import Glibc

/// Recursive inotify watcher (Linux).
///
/// - Folders are watched by the real folder, symbolic links are not followed, and every folder is visited
///   once (device + inode), so `loop -> .` and bind mounts cannot create endless or duplicate watches.
/// - A folder that appears (created or moved in) is armed first and reported as
///   ``VaultChange/subtreeChanged(_:)`` afterwards, so files that were created before the watch existed
///   are found by the consumer's rescan. A folder that disappears (deleted or moved away) loses its watches.
/// - Kernel queue overflow (`IN_Q_OVERFLOW`) re-arms every watch and reports ``VaultChange/rescan``.
/// - Reading the kernel queue and handling events are separate (a reader thread and a serial queue), so the
///   queue drains quickly and overflows as rarely as possible.
final class InotifyWatcher: VaultWatcher, @unchecked Sendable {
    private struct RawEvent {
        var wd: Int32
        var mask: UInt32
        var name: String
        /// The kernel name is not valid UTF-8: no path can be built, so the parent folder is rescanned instead.
        var nameIsInvalid = false
    }

    /// `IN_MOVE_SELF`, `IN_DELETE_SELF` and `IN_UNMOUNT` matter for the root: inotify follows the inode, so a
    /// renamed or replaced vault folder would otherwise keep reporting the old inode's contents.
    private static let watchMask = UInt32(
        IN_MODIFY | IN_CLOSE_WRITE | IN_MOVED_TO | IN_MOVED_FROM | IN_DELETE | IN_CREATE | IN_MOVE_SELF
            | IN_DELETE_SELF | IN_UNMOUNT)

    private let vault: Vault
    private let rootPath: String
    private let lock = NSLock()
    private var fd: Int32 = -1
    private var watches: [Int32: String] = [:]  // wd -> relative directory path ("" = root); guarded by `lock`
    private var sink: ChangeSink?
    private var running = false
    /// Incremented by every `start`. The reader thread and the queued batches of an earlier start carry
    /// their own number and stop working (or are dropped) as soon as it no longer matches, even if the
    /// watcher was started again meanwhile; two inotify instances never mix their descriptors.
    private var generation = 0
    /// Write end of the pipe that wakes the reader thread out of `poll` (the read end belongs to the thread).
    private var wakeWrite: Int32 = -1
    private let worker = DispatchQueue(label: "note62.vaultkit.inotify")
    /// Polling that covers the whole vault once inotify cannot (watch limit reached, root replaced).
    private var fallback: PollingWatcher?
    private let fallbackInterval: TimeInterval
    /// Timeout of the reader's `poll` in milliseconds (-1 = none). Only tests change it, to prove that the
    /// wake pipe alone ends the reader thread.
    private let pollTimeoutMilliseconds: Int32
    /// Entered when a reader thread starts and left when it has closed its descriptors and is about to exit.
    private let readerGroup = DispatchGroup()
    /// Test hook: makes arming of the given relative path fail as if the watch limit (`ENOSPC`) was reached.
    /// Returns the errno to fail with, or `nil`.
    var armFailureForTesting: (@Sendable (String) -> Int32?)?

    init(vault: Vault, fallbackInterval: TimeInterval = 2, pollTimeoutMilliseconds: Int32 = 1000) {
        self.vault = vault
        self.pollTimeoutMilliseconds = pollTimeoutMilliseconds
        rootPath = vault.rootURL.path
        self.fallbackInterval = fallbackInterval
    }

    /// True once the watcher gave up on inotify for part of the vault and polls the whole vault instead.
    var isDegraded: Bool {
        lock.lock()
        defer { lock.unlock() }
        return fallback != nil
    }

    /// Number of active watches (for tests and diagnostics).
    var watchCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return watches.count
    }

    func start(_ handler: @escaping @Sendable ([VaultChange]) -> Void) throws {
        lock.lock()
        defer { lock.unlock() }
        guard !running else { return }
        let descriptor = inotify_init1(Int32(IN_CLOEXEC))
        guard descriptor >= 0 else { throw VaultError.io(path: rootPath, message: "inotify_init1 failed: \(errno)") }
        fd = descriptor
        do {
            var visited = Set<String>()
            try arm("", visited: &visited)
        } catch {
            teardownWatches()
            close(descriptor)
            fd = -1
            throw error
        }
        var pipeEnds: [Int32] = [-1, -1]
        guard pipe(&pipeEnds) == 0 else {
            let code = errno
            teardownWatches()
            close(descriptor)
            fd = -1
            throw VaultError.io(path: rootPath, message: "pipe failed: \(code)")
        }
        for end in pipeEnds { _ = fcntl(end, F_SETFD, FD_CLOEXEC) }
        wakeWrite = pipeEnds[1]
        sink = ChangeSink(handler)
        running = true
        generation += 1
        let myGeneration = generation
        let wakeRead = pipeEnds[0]
        let wakeEnd = pipeEnds[1]
        readerGroup.enter()
        let thread = Thread { [self] in
            readLoop(descriptor, wakeRead: wakeRead, wakeWrite: wakeEnd, generation: myGeneration)
        }
        thread.name = "note62.vaultkit.inotify-reader"
        thread.start()
    }

    func stop() {
        lock.lock()
        running = false
        let closingSink = sink
        sink = nil
        let poller = fallback
        fallback = nil
        if wakeWrite >= 0 {
            var byte: UInt8 = 1
            _ = write(wakeWrite, &byte, 1)  // wakes the reader out of `poll` at once
        }
        lock.unlock()
        poller?.stop()
        closingSink?.close()
        // The reader thread notices `running == false`, closes the descriptors and exits.
    }

    /// Test hook: waits until every reader thread started so far has closed its descriptors and finished.
    /// Returns false when that did not happen within `timeout` seconds.
    func waitForReaderExitForTesting(timeout: TimeInterval) -> Bool {
        readerGroup.wait(timeout: .now() + timeout) == .success
    }

    // MARK: Watches (call with `lock` held)

    private func absolute(_ relative: String) -> String {
        relative.isEmpty ? rootPath : rootPath + "/" + relative
    }

    private func teardownWatches() {
        for wd in watches.keys { inotify_rm_watch(fd, wd) }
        watches = [:]
    }

    /// Watches `relative` and its real subfolders. Throws only for the root; a failure deeper down (for
    /// example the system's watch limit) is reported to the caller as an error so `start` can fall back.
    private func arm(_ relative: String, visited: inout Set<String>) throws {
        var info = stat()
        guard lstat(absolute(relative), &info) == 0 else {
            let code = errno
            // A missing or unwatchable *root* must fail `start`, so that the caller falls back to polling.
            if relative.isEmpty { throw VaultError.notFound(rootPath) }
            // A subfolder that vanished while we walked is fine, the parent's events cover it. Anything else
            // (EACCES, ELOOP, EIO...) means part of the vault cannot be seen: that is an error, not silence.
            if code == ENOENT || code == ENOTDIR { return }
            throw VaultError.io(path: absolute(relative), message: "lstat failed: \(String(cString: strerror(code)))")
        }
        guard (info.st_mode & mode_t(S_IFMT)) == mode_t(S_IFDIR) else {
            if relative.isEmpty { throw VaultError.notFound(rootPath) }
            return  // turned into a file or a link meanwhile: not part of the vault
        }
        guard visited.insert("\(info.st_dev):\(info.st_ino)").inserted else { return }
        if let injected = armFailureForTesting?(relative) {
            if injected == ENOENT || injected == ENOTDIR { return }
            throw VaultError.io(
                path: absolute(relative), message: "inotify_add_watch failed: \(String(cString: strerror(injected)))")
        }
        let wd = inotify_add_watch(fd, absolute(relative), Self.watchMask)
        guard wd >= 0 else {
            let code = errno
            if code == ENOENT || code == ENOTDIR { return }  // vanished meanwhile
            // EACCES, ENOSPC (watch limit), ENOMEM...: the folder cannot be watched. Never silently.
            throw VaultError.io(
                path: absolute(relative), message: "inotify_add_watch failed: \(String(cString: strerror(code)))")
        }
        // The same inode always gets the same wd. The path of the *latest* walk wins: after a rename or a
        // `RENAME_EXCHANGE` the old mapping is stale. (Within one walk `visited` already prevents a folder
        // reachable by two paths, e.g. a bind mount, from being armed twice.)
        watches[wd] = relative
        let names: [String]
        do {
            names = try FileManager.default.contentsOfDirectory(atPath: absolute(relative))
        } catch {
            // Vanished meanwhile: fine. Unreadable (EACCES...): the children cannot be watched, which must not
            // pass silently.
            if (try? FileKind.inspect(path: absolute(relative))) == .missing { return }
            throw VaultError.io(absolute(relative), error)
        }
        for name in names {
            let child = VaultPath.join(relative, name)
            if vault.isExcluded(child, isDirectory: true) { continue }
            try arm(child, visited: &visited)
        }
    }

    /// Drops the watches of `relative` and everything below it. A wd stays bound to its inode and would keep
    /// reporting the old path after a rename.
    private func disarm(under relative: String) {
        for (wd, path) in watches where VaultPath.isDescendant(path, of: relative) {
            watches[wd] = nil
            inotify_rm_watch(fd, wd)
        }
    }

    // MARK: Reading

    private func readLoop(_ descriptor: Int32, wakeRead: Int32, wakeWrite wakeEnd: Int32, generation: Int) {
        var buffer = [UInt8](repeating: 0, count: 256 * 1024)
        let headerSize = MemoryLayout<inotify_event>.size
        var failed = false
        while isCurrent(generation) {
            var pollDescriptors = [
                pollfd(fd: descriptor, events: Int16(POLLIN), revents: 0),
                pollfd(fd: wakeRead, events: Int16(POLLIN), revents: 0),
            ]
            let ready = poll(&pollDescriptors, 2, pollTimeoutMilliseconds)
            if ready < 0 {
                if errno == EINTR { continue }
                failed = true
                break
            }
            if ready == 0 || pollDescriptors[0].revents == 0 { continue }  // timeout, or only the wake pipe
            if pollDescriptors[0].revents & Int16(POLLERR | POLLHUP | POLLNVAL) != 0 {
                failed = true
                break
            }
            let count = read(descriptor, &buffer, buffer.count)
            if count <= 0 {
                if count < 0 && (errno == EINTR || errno == EAGAIN) { continue }
                failed = true
                break
            }
            var events: [RawEvent] = []
            var offset = 0
            while offset < count {
                let event = buffer.withUnsafeBytes { raw in
                    raw.loadUnaligned(fromByteOffset: offset, as: inotify_event.self)
                }
                let (wd, mask, length) = (event.wd, event.mask, Int(event.len))
                var name = ""
                var invalid = false
                if length > 0 {
                    let bytes = buffer[(offset + headerSize)..<(offset + headerSize + length)].prefix { $0 != 0 }
                    if let decoded = String(validating: bytes, as: UTF8.self) {
                        name = decoded
                    } else {
                        invalid = true
                    }
                }
                events.append(RawEvent(wd: wd, mask: mask, name: name, nameIsInvalid: invalid))
                offset += headerSize + length
            }
            let batch = events
            worker.async { [self] in handle(batch, generation: generation) }
        }
        lock.lock()
        if fd == descriptor {
            teardownWatches()
            fd = -1
        }
        close(descriptor)
        if wakeWrite == wakeEnd { wakeWrite = -1 }
        close(wakeRead)
        close(wakeEnd)
        lock.unlock()
        // The inotify descriptor broke while the watcher is still wanted: never go quiet, poll instead.
        if failed { readerFailed(generation: generation) }
        readerGroup.leave()
    }

    /// The reader could not go on (read/poll error): poll the whole vault and tell the consumer to rescan.
    private func readerFailed(generation: Int) {
        lock.lock()
        defer { lock.unlock() }
        guard running, self.generation == generation, let sink else { return }
        degradeToPolling()
        sink.deliver([.rescan])
    }

    /// Test hook: behaves as if reading the inotify descriptor had failed.
    func simulateReaderFailureForTesting() {
        let current = withLock { generation }
        readerFailed(generation: current)
    }

    private func isCurrent(_ generation: Int) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return running && self.generation == generation
    }

    // MARK: Handling

    private func handle(_ events: [RawEvent], generation: Int) {
        lock.lock()
        defer { lock.unlock() }
        guard running, self.generation == generation, let sink else { return }
        var changes: [VaultChange] = []
        // Two phases: first everything that goes away (disarm), only then the arming of folders that
        // appeared. A batch can contain both for the same path (`RENAME_EXCHANGE` of two folders, a folder
        // deleted and created again): arming first and disarming afterwards would drop the new watches.
        var foldersToArm: [String] = []
        // `IN_MODIFY` fires for every `write(2)`: a long stream of writes to one file is reduced to a single
        // event per file and batch (the kernel already merges identical neighbours); `.changed` only says
        // "look at this path again", so nothing is lost.
        var seenModifications = Set<String>()
        for event in events {
            if event.mask & ~UInt32(IN_ISDIR) == UInt32(IN_MODIFY) {
                guard seenModifications.insert("\(event.wd)/\(event.name)").inserted else { continue }
            }
            handle(event, into: &changes, foldersToArm: &foldersToArm)
        }
        var armed = Set<String>()
        for path in foldersToArm where armed.insert(path).inserted {
            var visited = Set<String>()
            do {
                try arm(path, visited: &visited)
            } catch {
                // Cannot watch the new folder (watch limit): poll the whole vault from now on.
                degradeToPolling()
                changes.append(.rescan)
            }
        }
        // Delivered while holding the lock would risk a deadlock if the handler calls `stop`.
        lock.unlock()
        sink.deliver(changes)
        lock.lock()
    }

    private func handle(_ event: RawEvent, into changes: inout [VaultChange], foldersToArm: inout [String]) {
        if event.mask & UInt32(IN_Q_OVERFLOW) != 0 {
            // Events were lost. Re-arm everything first (so nothing is missed while the consumer compares),
            // then ask the consumer for a full comparison.
            rearmAll()
            changes.append(.rescan)
            return
        }
        if event.mask & UInt32(IN_IGNORED) != 0 {
            watches[event.wd] = nil
            return
        }
        if event.mask & UInt32(IN_MOVE_SELF | IN_DELETE_SELF | IN_UNMOUNT) != 0 {
            // Moves and deletions of subfolders are reported by their parent (MOVED_FROM / DELETE). An unmount
            // is not: the kernel silently drops the watch of a folder on the unmounted file system, so the
            // folder is rescanned and armed again (it is now the plain mount point).
            if event.mask & UInt32(IN_UNMOUNT) != 0, let directory = watches[event.wd], !directory.isEmpty {
                changes.append(.subtreeChanged(directory))
                foldersToArm.append(directory)
                return
            }
            if watches[event.wd] == "" {
                // The vault folder was renamed, deleted or replaced: re-arm whatever is at the path now, keep
                // polling in case nothing is (the poller reports `rescan` when the folder reappears).
                rearmAll()
                degradeToPolling()
                changes.append(.rescan)
            }
            return
        }
        if event.nameIsInvalid {
            // Never drop an event silently: rescan the folder it happened in.
            if let directory = watches[event.wd] { changes.append(.subtreeChanged(directory)) }
            return
        }
        guard let directory = watches[event.wd], !event.name.isEmpty else { return }
        let path = VaultPath.join(directory, event.name)
        let isDirectory = event.mask & UInt32(IN_ISDIR) != 0
        if vault.isExcluded(path, isDirectory: isDirectory) { return }
        guard isDirectory else {
            changes.append(.changed(path))
            return
        }
        if event.mask & UInt32(IN_CREATE | IN_MOVED_TO) != 0 {
            foldersToArm.append(path)
            changes.append(.subtreeChanged(path))
        } else if event.mask & UInt32(IN_MOVED_FROM | IN_DELETE) != 0 {
            disarm(under: path)
            changes.append(.subtreeChanged(path))
        }
    }

    private func rearmAll() {
        teardownWatches()
        var visited = Set<String>()
        do {
            try arm("", visited: &visited)
        } catch {
            degradeToPolling()
        }
    }

    /// Starts polling the whole vault (call with `lock` held). Its batches go to the same consumer, so the
    /// consumer keeps getting changes for the folders inotify could not watch; duplicates are harmless.
    private func degradeToPolling() {
        guard fallback == nil, let sink else { return }
        let poller = PollingWatcher(vault: vault, interval: fallbackInterval, tolerateMissingRoot: true)
        do {
            try poller.start(sharing: sink)
            fallback = poller
        } catch {
            // Cannot happen with `tolerateMissingRoot`; the consumer still gets the `rescan` we emit.
        }
    }

    private func withLock<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }

    /// Test hook: behaves as if the kernel reported `IN_UNMOUNT` for the watched folder `relative`.
    func simulateUnmountForTesting(of relative: String) {
        worker.async { [self] in
            let (current, wd) = withLock { (generation, watches.first { $0.value == relative }?.key) }
            guard let wd else { return }
            handle([RawEvent(wd: wd, mask: UInt32(IN_UNMOUNT), name: "")], generation: current)
        }
    }

    /// Test hook: behaves as if the kernel reported a queue overflow.
    func simulateOverflowForTesting() {
        worker.async { [self] in
            let current = withLock { generation }
            handle([RawEvent(wd: -1, mask: UInt32(IN_Q_OVERFLOW), name: "")], generation: current)
        }
    }
}
#endif
