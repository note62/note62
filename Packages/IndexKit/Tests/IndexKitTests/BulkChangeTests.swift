import Foundation
import Testing
import VaultKit

@testable import IndexKit

/// `git pull`, `checkout`, `rebase` and `stash` change hundreds of notes at once (issue 592, part 1B): the index that
/// follows the watcher must end where an index built from scratch does, with few runs and without losing events.
@Suite struct BulkChangeTests {
    private func prepare(_ env: TestVault) throws {
        for index in 0..<300 { try env.write("bulk/n\(index).md", "# Old \(index)\n[[n\((index + 1) % 300)]]\n") }
    }

    /// 100 rewritten, 80 removed, 60 renamed, 120 added: the notes `n0…n299` of `prepare` after the operation.
    private func runBulk(_ env: TestVault) throws -> [VaultChange] {
        var changes: [VaultChange] = []
        for index in 0..<100 {
            try env.write("bulk/n\(index).md", "# New \(index)\n#tag\(index % 5)\n")
            changes.append(.changed("bulk/n\(index).md"))
        }
        for index in 100..<180 {
            try env.remove("bulk/n\(index).md")
            changes.append(.changed("bulk/n\(index).md"))
        }
        for index in 180..<240 {
            try env.move("bulk/n\(index).md", "bulk/renamed-\(index).md")
            changes.append(.changed("bulk/n\(index).md"))
            changes.append(.changed("bulk/renamed-\(index).md"))
        }
        for index in 0..<120 {
            try env.write("added/a\(index).md", "# Added \(index)\n")
            changes.append(.changed("added/a\(index).md"))
        }
        return changes
    }

    private func paths(_ index: VaultIndex) async throws -> [String] {
        try await index.notes().map(\.path).sorted()
    }

    private func expectSameAsFresh(_ env: TestVault, _ index: VaultIndex) async throws {
        let fresh = try VaultIndex.open(vault: env.vault, directory: env.indexDirectory.appendingPathComponent("fresh"))
        try await VaultIndexer(vault: env.vault, index: fresh).sync()
        #expect(try await paths(index) == paths(fresh))
        #expect(try await index.notes().map(\.title).sorted() == fresh.notes().map(\.title).sorted())
    }

    @Test(.timeLimit(.minutes(2)))
    func oneBatchOfHundredsOfChangesLeavesTheIndexLikeAFreshOne() async throws {
        let env = try TestVault()
        let index = try env.openIndex()
        let indexer = VaultIndexer(vault: env.vault, index: index)
        try prepare(env)
        try await indexer.sync()

        let changes = try runBulk(env)
        let report = try await indexer.apply(changes.coalesced())

        #expect(report.removed >= 80)
        try await expectSameAsFresh(env, index)
    }

    @Test(.timeLimit(.minutes(2)))
    func aRescanInsteadOfHundredsOfPathsGivesTheSameIndex() async throws {
        let env = try TestVault()
        let index = try env.openIndex()
        let indexer = VaultIndexer(vault: env.vault, index: index)
        try prepare(env)
        try await indexer.sync()

        _ = try runBulk(env)
        try await indexer.apply([.rescan])

        try await expectSameAsFresh(env, index)
    }

    @Test(.timeLimit(.minutes(2)))
    func followingASettledStreamNeedsFewRuns() async throws {
        let env = try TestVault()
        let index = try env.openIndex()
        let indexer = VaultIndexer(vault: env.vault, index: index)
        try prepare(env)
        try await indexer.sync()

        // The settler delivers a small first batch at once, so how many runs a slow machine produces depends on how
        // fast the events reach it. The consumer therefore starts only after the settler has taken all of them (the
        // gate reports the end of the source): the result no longer depends on wall-clock speed.
        let (source, continuation) = AsyncStream<[VaultChange]>.makeStream()
        let (drained, drainedSignal) = AsyncStream<Void>.makeStream()
        let iterator = IteratorBox(source.makeAsyncIterator())
        let gated = AsyncStream<[VaultChange]>(unfolding: {
            let batch = await iterator.next()
            if batch == nil { drainedSignal.finish() }
            return batch
        })
        let settled = gated.settled(
            ChangeSettlingPolicy(
                burstThreshold: 20, quiet: .milliseconds(100), maxWait: .seconds(2), rescanThreshold: 400))
        // The watcher reports the operation in callbacks of a few paths each.
        let changes = try runBulk(env)
        for start in stride(from: 0, to: changes.count, by: 3) {
            continuation.yield(Array(changes[start..<min(start + 3, changes.count)]))
        }
        continuation.finish()
        for await _ in drained {}

        let runs = RunCounter()
        await indexer.follow(settled, onReport: { _ in runs.add() })

        #expect(runs.count == 1, "\(runs.count) runs for \(changes.count) events")
        try await expectSameAsFresh(env, index)
    }
}

private final class IteratorBox: @unchecked Sendable {
    private var iterator: AsyncStream<[VaultChange]>.Iterator
    init(_ iterator: AsyncStream<[VaultChange]>.Iterator) { self.iterator = iterator }
    func next() async -> [VaultChange]? { await iterator.next() }
}

private final class RunCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0
    var count: Int { lock.withLock { value } }
    func add() { lock.withLock { value += 1 } }
}
