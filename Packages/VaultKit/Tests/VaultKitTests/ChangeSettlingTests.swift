import Foundation
import Testing

@testable import VaultKit

@Suite struct ChangeSettlingTests {
    private let fast = ChangeSettlingPolicy(
        burstThreshold: 20, quiet: .milliseconds(80), maxWait: .seconds(2), rescanThreshold: 400)

    private func collect(_ stream: AsyncStream<[VaultChange]>) async -> [[VaultChange]] {
        var batches: [[VaultChange]] = []
        for await batch in stream { batches.append(batch) }
        return batches
    }

    @Test func coalescingRemovesDuplicatesAndKeepsOrder() {
        let list: [VaultChange] = [.changed("a.md"), .changed("b.md"), .changed("a.md"), .subtreeChanged("x")]
        #expect(list.coalesced() == [.changed("a.md"), .changed("b.md"), .subtreeChanged("x")])
    }

    @Test func aRescanSwallowsEverythingElse() {
        #expect([.changed("a.md"), .rescan, .subtreeChanged("x")].coalesced() == [.rescan])
    }

    @Test func tooManyChangesBecomeOneRescan() {
        let many = (0..<500).map { VaultChange.changed("n\($0).md") }
        #expect(many.coalesced(rescanThreshold: 400) == [.rescan])
        #expect(Array(many.prefix(400)).coalesced(rescanThreshold: 400).count == 400)
    }

    @Test(.timeLimit(.minutes(1)))
    func aSmallBatchPassesAtOnceAndUnchanged() async {
        let (source, continuation) = AsyncStream<[VaultChange]>.makeStream()
        let settled = source.settled(fast)
        continuation.yield([.changed("a.md")])
        var iterator = settled.makeAsyncIterator()
        // No quiet period for one edit: the answer comes while the source is still open.
        #expect(await iterator.next() == [.changed("a.md")])
        continuation.finish()
        #expect(await iterator.next() == nil)
    }

    @Test(.timeLimit(.minutes(1)))
    func aBurstOfHundredsOfBatchesArrivesAsFewBatches() async {
        let (source, continuation) = AsyncStream<[VaultChange]>.makeStream()
        let settled = source.settled(fast)
        // `git checkout`: 300 files in 100 callbacks of three events, changed, added and removed alike.
        for group in 0..<100 {
            continuation.yield((0..<3).map { .changed("dir/n\(group * 3 + $0).md") })
        }
        continuation.finish()
        let batches = await collect(settled)
        #expect(batches.count <= 3, "got \(batches.count) batches")
        let all = batches.flatMap { $0 }
        #expect(all == [.rescan] || Set(all).count == 300)
    }

    @Test(.timeLimit(.minutes(1)))
    func smallCallbacksOfARunningBurstAreMergedWhileTheConsumerIsBusy() async {
        let (source, continuation) = AsyncStream<[VaultChange]>.makeStream()
        let settled = source.settled(fast)
        // `git checkout` as the watcher really delivers it: callbacks of three paths, a millisecond apart.
        let written = WrittenGroups()
        let writer = Task {
            for group in 0..<100 {
                continuation.yield((0..<3).map { .changed("n\(group * 3 + $0).md") })
                written.add()
                try? await Task.sleep(for: .milliseconds(1))
            }
            written.finish()
            continuation.finish()
        }
        var batches: [[VaultChange]] = []
        for await batch in settled {
            batches.append(batch)
            // The session handles a batch while the watcher goes on: it is busy until 25 more callbacks came, counted
            // and not timed, so a slow machine (callbacks far apart) does not turn the burst into many batches.
            let mark = written.count
            while written.count < mark + 25, !written.isFinished { try? await Task.sleep(for: .milliseconds(1)) }
        }
        writer.cancel()
        #expect(batches.count <= 6, "got \(batches.count) batches for 300 changes")
        #expect(batches.flatMap { $0 }.contains(.rescan) || Set(batches.flatMap { $0 }).count == 300)
    }

    @Test(.timeLimit(.minutes(1)))
    func aBurstThatKeepsGoingIsDeliveredAfterTheMaximumWait() async {
        let policy = ChangeSettlingPolicy(
            burstThreshold: 5, quiet: .milliseconds(200), maxWait: .milliseconds(400), rescanThreshold: 400)
        let (source, continuation) = AsyncStream<[VaultChange]>.makeStream()
        let settled = source.settled(policy)
        continuation.yield((100..<110).map { .changed("n\($0).md") })
        let writer = Task {
            for step in 0..<60 {
                continuation.yield([.changed("n\(step).md")])
                try? await Task.sleep(for: .milliseconds(20))
            }
            continuation.finish()
        }
        var iterator = settled.makeAsyncIterator()
        let first = await iterator.next()
        // Events keep coming every 20 ms (never quiet for 200 ms), yet the first batch is not held for the whole run.
        #expect((first?.count ?? 0) >= 10, "the burst was held back and not split up")
        #expect((first?.count ?? 0) < 60)
        writer.cancel()
        continuation.finish()
    }
}

/// How many callbacks the writer of a test has sent, and whether it is done.
private final class WrittenGroups: @unchecked Sendable {
    private let lock = NSLock()
    private var sent = 0
    private var done = false

    var count: Int { lock.withLock { sent } }
    var isFinished: Bool { lock.withLock { done } }
    func add() { lock.withLock { sent += 1 } }
    func finish() { lock.withLock { done = true } }
}
