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
                watcher.armFailureForTesting = { $0 == "Limited\(round)" }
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
