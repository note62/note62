import Foundation
import Testing

@testable import VaultKit

/// A polling scan is not atomic. These tests drive the watcher with scripted scans (no timer, no real file
/// system) to check that a move seen half-way never splits into two batches.
@Suite struct PollingSnapshotTests {
    typealias Stamp = PollingWatcher.Stamp

    /// Hands out the scripted snapshots one per scan; the last one repeats.
    private final class Script: @unchecked Sendable {
        private let lock = NSLock()
        private var snapshots: [[String: Stamp]]
        private(set) var scans = 0

        init(_ snapshots: [[String: Stamp]]) { self.snapshots = snapshots }

        func next() -> [String: Stamp] {
            lock.lock()
            defer { lock.unlock() }
            scans += 1
            return snapshots.count > 1 ? snapshots.removeFirst() : snapshots[0]
        }
    }

    private final class Batches: @unchecked Sendable {
        private let lock = NSLock()
        private var all: [[VaultChange]] = []
        func add(_ batch: [VaultChange]) {
            lock.lock()
            all.append(batch)
            lock.unlock()
        }
        var value: [[VaultChange]] {
            lock.lock()
            defer { lock.unlock() }
            return all
        }
    }

    private static let date = Date(timeIntervalSince1970: 1_000_000)

    private func file(_ identity: String, modified: Double = 0) -> Stamp {
        Stamp(
            isDirectory: false, size: 1, modified: Self.date.addingTimeInterval(modified), identity: identity)
    }

    /// Starts a watcher over `script`, polls `cycles` times and returns the delivered batches.
    private func run(_ script: Script, cycles: Int = 1) throws -> [[VaultChange]] {
        try withVault { vault, _ in
            let batches = Batches()
            let watcher = PollingWatcher(vault: vault, interval: 3600, scanner: { script.next() })
            try watcher.start { batches.add($0) }
            defer { watcher.stop() }
            for _ in 0..<cycles { watcher.pollNow() }
            // The sink delivers asynchronously on its own queue; wait until it has drained.
            let done = DispatchSemaphore(value: 0)
            let probe = ChangeSink { _ in done.signal() }
            probe.deliver([.rescan])
            _ = done.wait(timeout: .now() + 5)
            Thread.sleep(forTimeInterval: 0.05)
            return batches.value
        }
    }

    /// Scan 0 is the baseline taken by `start`; the rest are the poll's scans.
    @Test func aMoveSeenAtBothPathsIsDeliveredAsOneBatch() throws {
        let before = ["nova.md": file("1")]
        let torn = ["nova.md": file("1"), "Slozka/jina.md": file("1")]  // scan overlapped the move
        let after = ["Slozka/jina.md": file("1")]
        let batches = try run(Script([before, torn, after, after]))
        #expect(batches.count == 1)
        #expect(Set(batches.first ?? []) == [.changed("nova.md"), .changed("Slozka/jina.md")])
    }

    @Test func aQuietVaultCostsOneScanPerCycle() throws {
        let same = ["a.md": file("1")]
        let script = Script([same])
        let batches = try run(script, cycles: 3)
        #expect(batches.isEmpty)
        #expect(script.scans == 1 + 3)  // baseline + one per cycle
    }

    @Test func aStableChangeNeedsOnlyOneVerificationScan() throws {
        let before = ["a.md": file("1")]
        let after = ["a.md": file("1", modified: 5)]
        let script = Script([before, after])
        let batches = try run(script)
        #expect(batches == [[.changed("a.md")]])
        #expect(script.scans == 3)  // baseline, first scan, verification
    }

    @Test func constantWritesAreReportedAfterTheBound() throws {
        let before = ["a.md": file("1")]
        let moving = (1...20).map { ["a.md": file("1", modified: Double($0))] }
        let script = Script([before] + moving)
        let batches = try run(script)
        #expect(batches == [[.changed("a.md")]])
        #expect(script.scans == 1 + 1 + PollingWatcher.maxVerificationScans)
    }

    @Test func aStopDuringVerificationDeliversNothing() throws {
        try withVault { vault, _ in
            let batches = Batches()
            let box = WatcherBox()
            let script = Script([
                ["a.md": file("1")], ["a.md": file("1", modified: 1)], ["a.md": file("1", modified: 2)],
            ])
            let watcher = PollingWatcher(
                vault: vault, interval: 3600,
                scanner: {
                    let snapshot = script.next()
                    if script.scans == 3 { box.watcher?.stop() }  // stop between verification scans
                    return snapshot
                })
            box.watcher = watcher
            try watcher.start { batches.add($0) }
            watcher.pollNow()
            Thread.sleep(forTimeInterval: 0.1)
            #expect(batches.value.isEmpty)
            #expect(script.scans <= 3)
        }
    }

    private final class WatcherBox: @unchecked Sendable { var watcher: PollingWatcher? }
}
