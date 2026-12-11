import Foundation
import Testing

@testable import VaultKit

@Suite struct LockTests {
    /// Many contenders against a leftover ("stale") lock file: the lock is never held by two at once, and
    /// nobody removes a lock that another contender has just taken.
    @Test func neverTwoHoldersAtOnceEvenWithAStaleLockFile() throws {
        let folder = try TempFolder()
        defer { folder.cleanup() }
        let lockPath = folder.path("work.lock")
        try folder.write("work.lock", "")  // left over from a crashed holder
        let old = Date().addingTimeInterval(-3600)
        try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: lockPath)

        let monitor = HolderMonitor()
        DispatchQueue.concurrentPerform(iterations: 32) { _ in
            for _ in 0..<15 {
                do {
                    try AtomicFile.withLock(at: lockPath) {
                        monitor.enter()
                        Thread.sleep(forTimeInterval: 0.001)
                        monitor.leave()
                    }
                } catch {
                    monitor.recordFailure("\(error)")
                }
            }
        }
        #expect(monitor.maximumHolders == 1)
        #expect(monitor.entered == 32 * 15, "failures: \(monitor.failures)")
        #expect(!folder.exists("work.lock"))
    }
}

private final class HolderMonitor: @unchecked Sendable {
    private let lock = NSLock()
    private var current = 0
    private(set) var maximumHolders = 0
    private(set) var entered = 0
    private(set) var failures: [String] = []

    func enter() {
        lock.lock()
        current += 1
        entered += 1
        maximumHolders = max(maximumHolders, current)
        lock.unlock()
    }

    func leave() {
        lock.lock()
        current -= 1
        lock.unlock()
    }

    func recordFailure(_ message: String) {
        lock.lock()
        failures.append(message)
        lock.unlock()
    }
}

@Suite struct StreamFinishTests {
    private func finishes(_ stream: AsyncStream<[VaultChange]>) async -> Bool {
        await withTaskGroup(of: Bool.self) { group in
            group.addTask {
                for await _ in stream {}
                return true
            }
            group.addTask {
                try? await Task.sleep(for: .seconds(10))
                return false
            }
            let result = await group.next() ?? false
            group.cancelAll()
            return result
        }
    }

    @Test(arguments: [VaultWatchBackend.polling(interval: 0.01), VaultWatchBackend.automatic])
    func releasingTheWatcherEndsTheStream(backend: VaultWatchBackend) async throws {
        let folder = try TempFolder()
        defer { folder.cleanup() }
        let vault = try Vault.open(at: folder.url)
        var watcher: (any VaultWatcher)? = vault.makeWatcher(backend: backend)
        let stream = try watcher?.startStream()
        watcher = nil  // released without stop()
        #expect(await finishes(try #require(stream)))
    }

    @Test func stoppingTheWatcherEndsTheStream() async throws {
        let folder = try TempFolder()
        defer { folder.cleanup() }
        let vault = try Vault.open(at: folder.url)
        let watcher = vault.makeWatcher(backend: .polling(interval: 0.01))
        let stream = try watcher.startStream()
        watcher.stop()
        #expect(await finishes(stream))
    }
}

@Suite(.serialized) struct PrivateNoteTests {
    @Test func aPrivateNoteNeverExistsReadableByOthers() throws {
        try withVault { vault, folder in
            try vault.writeNote("secret", to: "private.md")
            chmod(folder.path("private.md"), 0o600)
            let seen = ModeLog()
            let hookPrefix = folder.url.path
            AtomicFile.fsyncHook.set(prefix: hookPrefix) { descriptor in
                var info = stat()
                if fstat(descriptor, &info) == 0 { seen.add(UInt32(info.st_mode) & 0o777) }
                return fsync(descriptor)
            }
            defer { AtomicFile.fsyncHook.set(prefix: hookPrefix, nil) }
            // Watch the folder from another thread while the replacement is written: no replacement file may
            // ever be seen with a mode that others could read.
            let sampler = ModeSampler(folder: folder.url.path)
            sampler.start()
            for index in 0..<50 { try vault.writeNote("secret \(index)", to: "private.md") }
            sampler.stop()
            #expect(seen.all.count == 50)
            #expect(seen.all.allSatisfy { $0 == 0o600 })
            #expect(sampler.samples > 0)
            #expect(sampler.widest & 0o077 == 0, "saw mode \(String(sampler.widest, radix: 8))")
            let mode = try FileManager.default.attributesOfItem(atPath: folder.path("private.md"))[.posixPermissions]
            #expect((mode as? NSNumber)?.intValue == 0o600)
        }
    }
}

private final class ModeLog: @unchecked Sendable {
    private let lock = NSLock()
    private var modes: [UInt32] = []

    func add(_ mode: UInt32) {
        lock.lock()
        modes.append(mode)
        lock.unlock()
    }

    var all: [UInt32] {
        lock.lock()
        defer { lock.unlock() }
        return modes
    }
}

/// Polls the folder and records the union of the modes of every file it can see.
private final class ModeSampler: @unchecked Sendable {
    private let folder: String
    private let lock = NSLock()
    private var running = true
    private var union: UInt32 = 0
    private var sampleCount = 0
    private let done = DispatchSemaphore(value: 0)

    init(folder: String) { self.folder = folder }

    func start() {
        Thread { [self] in
            while isRunning {
                for name in (try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? [] {
                    var info = stat()
                    // Regular files only (the `.note62` folder itself is 0755 by design).
                    if lstat(folder + "/" + name, &info) == 0, info.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG) {
                        add(UInt32(info.st_mode) & 0o777)
                    }
                }
            }
            done.signal()
        }.start()
    }

    func stop() {
        lock.lock()
        running = false
        lock.unlock()
        done.wait()
    }

    var samples: Int {
        lock.lock()
        defer { lock.unlock() }
        return sampleCount
    }

    var widest: UInt32 {
        lock.lock()
        defer { lock.unlock() }
        return union
    }

    private var isRunning: Bool {
        lock.lock()
        defer { lock.unlock() }
        return running
    }

    private func add(_ mode: UInt32) {
        lock.lock()
        union |= mode
        sampleCount += 1
        lock.unlock()
    }
}

#if os(Linux)
@Suite struct InotifyUnmountTests {
    /// A real unmount needs root, so the kernel's `IN_UNMOUNT` for a subfolder is injected: the folder must be
    /// reported for a rescan and be watched again afterwards (the kernel has dropped its watch).
    @Test func unmountOfASubfolderRescansAndRearmsIt() throws {
        try withVault { vault, folder in
            try folder.write("Mount/a.md")
            let collector = ChangeCollector()
            let watcher = InotifyWatcher(vault: vault)
            try watcher.start(collector.handler)
            defer { watcher.stop() }
            let before = watcher.watchCount
            watcher.simulateUnmountForTesting(of: "Mount")
            #expect(collector.waitFor(.subtreeChanged("Mount")))
            try vault.writeNote("x", to: "Mount/new.md")
            #expect(collector.waitFor(.changed("Mount/new.md")))
            #expect(watcher.watchCount == before)
        }
    }
}
#endif

@Suite struct NoFlockTests {
    private static let codes: [Int32] = [EOPNOTSUPP, ENOTSUP, ENOLCK]

    /// Without `flock` support the very first operation must work at once: no leftover lock file of the
    /// failed `flock` attempt that the fallback would then wait for (seconds) or time out on.
    @Test(arguments: codes)
    func lockWithoutFlockSupportDoesNotWaitForItsOwnFile(code: Int32) throws {
        let folder = try TempFolder()
        defer { folder.cleanup() }
        AtomicFile.flockHook.set(prefix: folder.url.path, failingWith: code)
        defer { AtomicFile.flockHook.set(prefix: folder.url.path, failingWith: nil) }
        let started = Date()
        var ran = false
        try AtomicFile.withLock(at: folder.path("x.lock")) {
            ran = true
            #expect(folder.exists("x.lock"))  // the fallback lock itself
        }
        #expect(ran)
        #expect(Date().timeIntervalSince(started) < 1)
        #expect(!folder.exists("x.lock"))
    }

    @Test func fallbackLockStillExcludesConcurrentHolders() throws {
        let folder = try TempFolder()
        defer { folder.cleanup() }
        AtomicFile.flockHook.set(prefix: folder.url.path, failingWith: ENOTSUP)
        defer { AtomicFile.flockHook.set(prefix: folder.url.path, failingWith: nil) }
        let lockPath = folder.path("y.lock")
        let monitor = HolderMonitor()
        DispatchQueue.concurrentPerform(iterations: 8) { _ in
            for _ in 0..<5 {
                do {
                    try AtomicFile.withLock(at: lockPath) {
                        monitor.enter()
                        Thread.sleep(forTimeInterval: 0.001)
                        monitor.leave()
                    }
                } catch {
                    monitor.recordFailure("\(error)")
                }
            }
        }
        #expect(monitor.maximumHolders == 1)
        #expect(monitor.entered == 40, "failures: \(monitor.failures)")
    }

    @Test func manifestCreationWorksWithoutFlockAndHardLinks() throws {
        let folder = try TempFolder()
        defer { folder.cleanup() }
        AtomicFile.flockHook.set(prefix: folder.url.path, failingWith: EOPNOTSUPP)
        defer { AtomicFile.flockHook.set(prefix: folder.url.path, failingWith: nil) }
        AtomicFile.linkHook.set { _, _ in
            errno = EOPNOTSUPP
            return -1
        }
        defer { AtomicFile.linkHook.set(nil) }
        let started = Date()
        let vault = try Vault.open(at: folder.url)
        #expect(Date().timeIntervalSince(started) < 2)
        #expect(try Vault.open(at: folder.url).id == vault.id)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path(".note62")) == ["vault.json"])
    }
}
