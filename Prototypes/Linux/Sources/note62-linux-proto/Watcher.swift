#if canImport(Glibc)
import Foundation
import Glibc

enum WatchEvent: Sendable {
    case changed(String)      // a file was created, modified, moved in or deleted (re-check the path)
    case removedTree(String)  // a directory was deleted or moved away
    case overflow             // the kernel queue overflowed: the watcher has re-armed its watches,
                              // the consumer must compare the whole vault with the index
}

/// Recursive inotify watcher (Linux only).
/// macOS would use FSEvents instead; this is the platform seam described in docs/13-headless.md.
///
/// Two threads: the reader thread only drains the kernel queue (so that it overflows as rarely as possible);
/// the worker thread resolves paths, maintains the watches and calls `onEvents` with batches.
final class InotifyWatcher: @unchecked Sendable {
    private struct Raw { var wd: Int32; var mask: UInt32; var name: String }

    private let fd: Int32
    private let root: String
    private var watches: [Int32: String] = [:]  // wd -> directory path (worker thread; guarded by `lock`)
    private let lock = NSLock()
    private var queue: [Raw] = []
    private let queueLock = NSLock()
    private let wake = DispatchSemaphore(value: 0)
    private let onEvents: @Sendable ([WatchEvent]) -> Void
    private let mask = UInt32(IN_CLOSE_WRITE | IN_MOVED_TO | IN_MOVED_FROM | IN_DELETE | IN_CREATE)
    /// Test hook: the reader sleeps this long before its first read, so the kernel queue (default 16 384
    /// events) can be overflowed on purpose. Set via `N62_TEST_READER_STALL_S`.
    private let readerStall: Double

    init(root: String, onEvents: @escaping @Sendable ([WatchEvent]) -> Void) throws {
        fd = inotify_init1(Int32(IN_CLOEXEC))
        guard fd >= 0 else { throw NSError(domain: "inotify_init1", code: Int(errno)) }
        self.root = root
        self.onEvents = onEvents
        readerStall = Double(ProcessInfo.processInfo.environment["N62_TEST_READER_STALL_S"] ?? "") ?? 0
        var none: [WatchEvent]? = nil
        try addRecursive(root, events: &none)
    }

    var watchCount: Int {
        lock.lock(); defer { lock.unlock() }
        return watches.count
    }

    private func add(_ dir: String) throws {
        let wd = inotify_add_watch(fd, dir, mask)
        guard wd >= 0 else { throw NSError(domain: "inotify_add_watch \(dir)", code: Int(errno)) }
        lock.lock(); defer { lock.unlock() }
        // The same directory reached by another path (bind mount, hard-linked tree) gets the same wd;
        // never overwrite the path of an existing watch.
        if watches[wd] == nil { watches[wd] = dir }
    }

    /// lstat identity (device + inode) of a real directory; symbolic links are not followed.
    private static func realDirectoryIdentity(_ path: String) -> String? {
        var st = stat()
        guard lstat(path, &st) == 0, (st.st_mode & mode_t(S_IFMT)) == mode_t(S_IFDIR) else { return nil }
        return "\(st.st_dev):\(st.st_ino)"
    }

    /// Watches `dir` and its subdirectories. Symbolic links are not followed (a link such as `loop -> .`
    /// would otherwise recurse forever), and each directory is visited once, identified by dev+inode.
    /// When `events` is non-nil, every regular file found is reported as changed, because a directory
    /// that appears (create/move-in) may already contain notes.
    private func addRecursive(_ dir: String, events: inout [WatchEvent]?) throws {
        var visited = Set<String>()
        try addRecursive(dir, events: &events, visited: &visited)
    }

    private func addRecursive(_ dir: String, events: inout [WatchEvent]?, visited: inout Set<String>) throws {
        guard let id = Self.realDirectoryIdentity(dir), visited.insert(id).inserted else { return }
        try add(dir)
        let names = (try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? []
        for n in names where !n.hasPrefix(".") {
            let p = dir + "/" + n
            var st = stat()
            guard lstat(p, &st) == 0 else { continue }
            switch st.st_mode & mode_t(S_IFMT) {
            case mode_t(S_IFDIR): try addRecursive(p, events: &events, visited: &visited)
            case mode_t(S_IFREG): events?.append(.changed(p))
            default: break  // symlinks and special files are ignored
            }
        }
    }

    /// Drops the watches of `dir` and everything below it (directory moved away or deleted).
    /// Needed because a wd stays bound to the inode and would keep reporting the old path.
    private func removeWatches(under dir: String) {
        lock.lock()
        let stale = watches.filter { $0.value == dir || $0.value.hasPrefix(dir + "/") }.map(\.key)
        for wd in stale {
            watches[wd] = nil
            inotify_rm_watch(fd, wd)
        }
        lock.unlock()
    }

    func start() {
        let reader = Thread { [self] in
            if readerStall > 0 { Thread.sleep(forTimeInterval: readerStall) }
            var buf = [UInt8](repeating: 0, count: 256 * 1024)
            let headerSize = MemoryLayout<inotify_event>.size
            while true {
                let n = read(fd, &buf, buf.count)
                if n <= 0 {
                    if errno == EINTR { continue }
                    return
                }
                var raws: [Raw] = []
                var off = 0
                while off < n {
                    let (wd, m, len): (Int32, UInt32, Int) = buf.withUnsafeBytes { raw in
                        let ev = raw.loadUnaligned(fromByteOffset: off, as: inotify_event.self)
                        return (ev.wd, ev.mask, Int(ev.len))
                    }
                    var name = ""
                    if len > 0 {
                        let bytes = buf[(off + headerSize)..<(off + headerSize + len)].prefix { $0 != 0 }
                        name = String(decoding: bytes, as: UTF8.self)
                    }
                    raws.append(Raw(wd: wd, mask: m, name: name))
                    off += headerSize + len
                }
                queueLock.lock(); queue.append(contentsOf: raws); queueLock.unlock()
                wake.signal()
            }
        }
        reader.name = "inotify-reader"
        reader.start()

        let worker = Thread { [self] in
            while true {
                wake.wait()
                queueLock.lock(); let batch = queue; queue = []; queueLock.unlock()
                var out: [WatchEvent]? = []
                for raw in batch { handle(raw, into: &out) }
                if let out, !out.isEmpty { onEvents(out) }
            }
        }
        worker.name = "inotify-worker"
        worker.start()
    }

    private func handle(_ raw: Raw, into out: inout [WatchEvent]?) {
        if raw.mask & UInt32(IN_Q_OVERFLOW) != 0 {
            // Events were lost. Re-arm the watches of the whole vault first (so nothing is missed while the
            // consumer compares), then ask the consumer for a full comparison of vault and index.
            removeWatches(under: root)
            var noEvents: [WatchEvent]? = nil
            try? addRecursive(root, events: &noEvents)
            out?.append(.overflow)
            return
        }
        lock.lock(); let dir = watches[raw.wd]; lock.unlock()
        guard let dir, !raw.name.hasPrefix(".") else { return }
        let path = dir + "/" + raw.name
        if raw.mask & UInt32(IN_ISDIR) != 0 {
            if raw.mask & UInt32(IN_CREATE | IN_MOVED_TO) != 0 {
                try? addRecursive(path, events: &out)
            } else if raw.mask & UInt32(IN_MOVED_FROM | IN_DELETE) != 0 {
                removeWatches(under: path)
                out?.append(.removedTree(path))
            }
        } else {
            out?.append(.changed(path))
        }
    }
}
#endif
