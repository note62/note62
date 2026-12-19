import Foundation
import GRDB
import Testing
import VaultKit

@testable import IndexKit

/// An embedder that allows several calls at once and records how many ran side by side.
private final class ParallelEmbedder: TextEmbedder, @unchecked Sendable {
    let modelID = "parallel.1"
    let dimension = 32
    let concurrency: Int
    let base = FakeEmbedder(modelID: "parallel.1")
    private let lock = NSLock()
    private var running = 0
    private(set) var peak = 0

    init(concurrency: Int) {
        self.concurrency = concurrency
    }

    func embed(_ text: String) throws -> [Float] {
        lock.withLock {
            running += 1
            peak = max(peak, running)
        }
        defer { lock.withLock { running -= 1 } }
        Thread.sleep(forTimeInterval: 0.002)  // the model blocks for a while; the calls overlap
        return try base.embed(text)
    }
}

/// The vectors are computed several at a time (docs/17, "Rychlost"), with the same result as one at a time.
@Suite struct ConcurrentEmbeddingTests {
    let env: TestVault
    let index: VaultIndex

    init() async throws {
        env = try TestVault(copying: TestVault.sampleVault)
        index = try env.openIndex()
        try await VaultIndexer(vault: env.vault, index: index).sync()
    }

    private func enricher(_ embedder: any TextEmbedder, workers: Int = 6) -> IndexEnricher {
        var configuration = IndexEnricher.Configuration()
        configuration.maxEmbeddingWorkers = workers
        return IndexEnricher(
            vault: env.vault, index: index, embedder: embedder, extractor: nil, configuration: configuration)
    }

    private func vectors() async throws -> [Int64: Data] {
        try await index.read { db in
            var result: [Int64: Data] = [:]
            for row in try Row.fetchAll(db, sql: "SELECT chunk_id, vector FROM chunk_vectors") {
                result[row["chunk_id"]] = row["vector"]
            }
            return result
        }
    }

    @Test func callsRunSideBySideUpToTheLimitAndGiveTheSameVectors() async throws {
        let parallel = ParallelEmbedder(concurrency: 4)
        let report = try await enricher(parallel).run()
        let status = try await index.embeddingStatus()
        #expect(report.embeddedChunks == status.chunks)
        #expect(status.isComplete)
        #expect(parallel.peak > 1)
        #expect(parallel.peak <= 4)
        let together = try await vectors()

        // The same vault, one at a time: the same vectors for the same chunks.
        let other = try TestVault(copying: TestVault.sampleVault)
        let otherIndex = try other.openIndex()
        try await VaultIndexer(vault: other.vault, index: otherIndex).sync()
        let serial = ParallelEmbedder(concurrency: 1)
        try await IndexEnricher(vault: other.vault, index: otherIndex, embedder: serial, extractor: nil).run()
        #expect(serial.peak == 1)
        let alone = try await otherIndex.read { db in
            var result: [Int64: Data] = [:]
            for row in try Row.fetchAll(db, sql: "SELECT chunk_id, vector FROM chunk_vectors") {
                result[row["chunk_id"]] = row["vector"]
            }
            return result
        }
        #expect(alone == together)
    }

    @Test func theConfiguredLimitHoldsEvenWhenTheEmbedderAllowsMore() async throws {
        let parallel = ParallelEmbedder(concurrency: 16)
        try await enricher(parallel, workers: 2).run()
        #expect(parallel.peak <= 2)
        #expect(try await index.embeddingStatus().isComplete)
    }

    @Test func aRefusedChunkDoesNotStopTheOthers() async throws {
        let parallel = ParallelEmbedder(concurrency: 4)
        parallel.base.failing = "kolo"
        let report = try await enricher(parallel).run()
        #expect(report.failedChunks > 0)
        #expect(report.embeddedChunks > 0)
        #expect(try await index.scalar("SELECT count(*) FROM chunk_failures") == report.failedChunks)
        // Settled: the next run does not try them again.
        #expect(try await enricher(parallel).run().failedChunks == 0)
    }

    @Test func aCancelledRunStopsAndTheNextOneContinues() async throws {
        let parallel = ParallelEmbedder(concurrency: 4)
        let running = enricher(parallel)
        let task = Task { try await running.run() }
        task.cancel()
        _ = try? await task.value
        try await enricher(parallel).run()
        #expect(try await index.embeddingStatus().isComplete)
    }
}
