import Foundation
import Testing

@testable import VaultKit

private final class WatcherBox: @unchecked Sendable {
    var watcher: (any VaultWatcher)?
}

@Suite struct ConcurrentStopTests {
    /// `stop()` from inside the callback and from another thread at once must neither deadlock nor crash.
    @Test(arguments: [VaultWatchBackend.polling(interval: 0.01), VaultWatchBackend.automatic])
    func stopFromCallbackAndFromAnotherThread(backend: VaultWatchBackend) throws {
        try withVault { vault, _ in
            for round in 0..<20 {
                let box = WatcherBox()
                let watcher = vault.makeWatcher(backend: backend)
                box.watcher = watcher
                let started = DispatchSemaphore(value: 0)
                let finished = DispatchSemaphore(value: 0)
                try watcher.start { _ in
                    started.signal()
                    Thread.sleep(forTimeInterval: 0.005)
                    box.watcher?.stop()
                    finished.signal()
                }
                try vault.writeNote("r\(round)", to: "n\(round).md")
                #expect(started.wait(timeout: .now() + 10) == .success, "no batch in round \(round)")
                let other = DispatchSemaphore(value: 0)
                Thread {
                    watcher.stop()
                    other.signal()
                }.start()
                #expect(finished.wait(timeout: .now() + 10) == .success, "callback stop() hung in round \(round)")
                #expect(other.wait(timeout: .now() + 10) == .success, "outer stop() hung in round \(round)")
                box.watcher = nil
            }
        }
    }
}

#if os(Linux)
@Suite struct DegradedStopTests {
    /// After degrading to polling (injected ENOSPC) the poller and the inotify watcher share one sink; stopping
    /// from the handler and from outside at the same time must not deadlock.
    @Test func stopDuringDegradedPolling() throws {
        try withVault { vault, folder in
            for round in 0..<20 {
                let box = WatcherBox()
                let watcher = InotifyWatcher(vault: vault, fallbackInterval: 0.01)
                watcher.armFailureForTesting = { $0 == "Limited\(round)" ? ENOSPC : nil }
                box.watcher = watcher
                let started = DispatchSemaphore(value: 0)
                let finished = DispatchSemaphore(value: 0)
                try watcher.start { _ in
                    started.signal()
                    Thread.sleep(forTimeInterval: 0.005)
                    box.watcher?.stop()
                    finished.signal()
                }
                try folder.mkdir("Limited\(round)")
                #expect(started.wait(timeout: .now() + 10) == .success)
                let other = DispatchSemaphore(value: 0)
                Thread {
                    watcher.stop()
                    other.signal()
                }.start()
                #expect(finished.wait(timeout: .now() + 10) == .success, "handler stop() hung in round \(round)")
                #expect(other.wait(timeout: .now() + 10) == .success, "outer stop() hung in round \(round)")
                box.watcher = nil
            }
        }
    }
}
#endif

@Suite struct RestartTests {
    /// `stop(); start()` repeatedly while files are being written: a poll that is still running when the
    /// watcher is restarted must not touch the new run (data race, stale baseline). The last run reports.
    @Test(arguments: [VaultWatchBackend.polling(interval: 0.01), VaultWatchBackend.automatic])
    func repeatedRestartsDuringWritesKeepTheLastRunConsistent(backend: VaultWatchBackend) throws {
        try withVault { vault, _ in
            let watcher = vault.makeWatcher(backend: backend)
            let writing = FlagBox()
            let writerDone = DispatchSemaphore(value: 0)
            let writer = Thread {
                defer { writerDone.signal() }
                var index = 0
                while !writing.value {
                    _ = try? vault.writeNote("w\(index)", to: "w\(index % 20).md")
                    index += 1
                }
            }
            writer.start()
            defer { writing.set() }
            for _ in 0..<100 {
                try watcher.start { _ in }
                watcher.stop()
            }
            // Join the writer: a write still in flight would otherwise land in the last run and be reported
            // as a legitimate change. Writes made by the earlier runs are all done once this returns.
            writing.set()
            #expect(writerDone.wait(timeout: .now() + 10) == .success, "writer did not finish")

            // A native backend may still report the writer's last writes late (FSEvents coalesces and
            // delivers with latency). Events arrive in order, so once a marker written now is reported, every
            // earlier write has been delivered to this throwaway run and cannot show up in the next one.
            let drain = ChangeCollector()
            try watcher.start(drain.handler)
            try vault.writeNote("drain", to: "drain.md")
            #expect(drain.waitFor(.changed("drain.md")))
            watcher.stop()

            let collector = ChangeCollector()
            try watcher.start(collector.handler)
            defer { watcher.stop() }
            try vault.writeNote("last", to: "final.md")
            #expect(collector.waitFor(.changed("final.md")))
            // Nothing from the earlier runs leaked into the last run's stream: the writer was joined above, so
            // every change of the 20 files it used happened before this run started.
            #expect(
                !collector.all.contains { change in
                    if case .changed(let path) = change { return path.hasPrefix("w") && path != "final.md" }
                    return false
                })
        }
    }
}

private final class FlagBox: @unchecked Sendable {
    private let lock = NSLock()
    private var flag = false

    func set() {
        lock.lock()
        flag = true
        lock.unlock()
    }

    var value: Bool {
        lock.lock()
        defer { lock.unlock() }
        return flag
    }
}
