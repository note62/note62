import Foundation
import Testing

@testable import VaultKit

/// A watcher that is released without `stop()` must give everything back.
@Suite struct DroppedWatcherTests {
    private static let backends: [VaultWatchBackend] = [.automatic, .polling(interval: 0.01)]

    /// Number of open descriptors of this process (`/proc/self/fd` on Linux, `/dev/fd` on macOS).
    private func openDescriptorCount() -> Int {
        #if os(Linux)
        let directory = "/proc/self/fd"
        #else
        let directory = "/dev/fd"
        #endif
        return (try? FileManager.default.contentsOfDirectory(atPath: directory).count) ?? 0
    }

    private func wait(timeout: TimeInterval = 10, until condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            if Date() > deadline { return false }
            Thread.sleep(forTimeInterval: 0.005)
        }
        return true
    }

    @Test(arguments: backends)
    func droppingAStartedWatcherReleasesBackendThreadsAndDescriptors(backend: VaultWatchBackend) throws {
        try withVault { vault, folder in
            try folder.write("Sub/a.md")
            // Warm up once so that lazily created process-wide resources do not count as growth.
            do {
                let warmUp = vault.makeWatcher(backend: backend)
                try warmUp.start { _ in }
                warmUp.stop()
            }
            let baseline = openDescriptorCount()
            for round in 0..<100 {
                weak var engine: AnyObject?
                do {
                    let watcher = vault.makeWatcher(backend: backend)
                    engine = (watcher as? WatcherHandle)?.engine
                    try watcher.start { _ in }
                    #expect(engine != nil)
                }  // dropped here without stop()
                #expect(wait { engine == nil }, "engine of round \(round) is still alive")
            }
            // Reader threads exit asynchronously; their descriptors come back shortly after.
            #expect(wait { openDescriptorCount() <= baseline + 2 }, "\(openDescriptorCount()) vs \(baseline)")
        }
    }

    @Test(arguments: backends)
    func aDroppedWatcherDeliversNothingMore(backend: VaultWatchBackend) throws {
        try withVault { vault, _ in
            let collector = ChangeCollector()
            do {
                let watcher = vault.makeWatcher(backend: backend)
                try watcher.start(collector.handler)
            }
            try vault.writeNote("x", to: "late.md")
            #expect(!collector.wait(timeout: 0.5) { !$0.isEmpty })
        }
    }

    #if os(Linux)
    @Test func inotifyReaderThreadEndsPromptlyWhenStopped() throws {
        try withVault { vault, _ in
            // Without a poll timeout (-1) only the wake pipe can end the reader thread, so this cannot pass
            // by waiting out a timeout. Waiting for the thread itself (not for the process-wide descriptor
            // count, which other tests change at the same time) makes the check independent of timing.
            let watcher = InotifyWatcher(vault: vault, pollTimeoutMilliseconds: -1)
            try watcher.start { _ in }
            watcher.stop()
            #expect(watcher.waitForReaderExitForTesting(timeout: 30), "the reader thread did not end after stop()")
        }
    }
    #endif
}
