import Foundation
import GRDB
import Testing
import VaultKit

@testable import IndexKit

/// An embedder that takes several texts per call, like the model of the system, and is slow per call.
private final class BatchEmbedder: TextEmbedder, @unchecked Sendable {
    let modelID = "batch.1"
    let dimension = 32
    let concurrency = 8
    let batchSize = 16
    let base = FakeEmbedder(modelID: "batch.1")
    let delay: TimeInterval
    private let lock = NSLock()
    private var sizes: [Int] = []

    init(delay: TimeInterval = 0) {
        self.delay = delay
    }

    var batchSizes: [Int] { lock.withLock { sizes } }

    func embed(_ text: String) throws -> [Float] { try base.embed(text) }

    func embed(batch texts: [String]) throws -> [[Float]?] {
        lock.withLock { sizes.append(texts.count) }
        Thread.sleep(forTimeInterval: delay)
        return texts.map { try? base.embed($0) }
    }
}

/// The vectors are made several chunks per call of the embedder (docs/17, "Rychlost").
@Suite struct BatchEmbeddingTests {
    @Test func theEnricherGivesTheEmbedderBatchesAndStoresTheSameVectors() async throws {
        let env = try TestVault(copying: TestVault.sampleVault)
        let index = try env.openIndex()
        try await VaultIndexer(vault: env.vault, index: index).sync()
        let embedder = BatchEmbedder()
        try await IndexEnricher(vault: env.vault, index: index, embedder: embedder, extractor: nil).run()
        #expect(try await index.embeddingStatus().isComplete)
        #expect(embedder.batchSizes.allSatisfy { $0 <= embedder.batchSize })
        #expect(embedder.batchSizes.contains { $0 > 1 })
        // Each chunk has the vector the text alone gets.
        let rows = try await index.read { db in
            try Row.fetchAll(
                db,
                sql: """
                    SELECT n.title, c.heading, c.text, v.vector FROM chunk_vectors v
                    JOIN chunks c ON c.id = v.chunk_id JOIN notes n ON n.id = c.note_id
                    """
            ).map { row -> (String, Data) in
                (NoteChunk.embeddedText(title: row["title"], heading: row["heading"], text: row["text"]), row["vector"])
            }
        }
        #expect(!rows.isEmpty)
        for (text, stored) in rows {
            #expect(stored == VectorMath.encode(VectorMath.normalized(try embedder.embed(text))))
        }
    }

    /// A vault of the size of a real one: the run ends in time and the full text search answers meanwhile.
    @Test(.timeLimit(.minutes(2))) func aLargeVaultIsDoneInTimeAndTheFullTextWorksMeanwhile() async throws {
        let env = try TestVault()
        let paragraph = "Servis kola na jaře: promazat řetěz, seřídit brzdy a zkontrolovat pláště před sezónou."
        for number in 0..<2_000 {
            let sections = (1...3).map { "## Část \($0)\n\n\(paragraph) Poznámka \(number), část \($0)." }
            let text = "# Note \(number)\n\n" + sections.joined(separator: "\n\n")
            try env.write("Notes/\(number / 100)/Note \(number).md", text)
        }
        let index = try env.openIndex()
        try await VaultIndexer(vault: env.vault, index: index).sync()
        let chunks = try await index.embeddingStatus().chunks
        #expect(chunks >= 6_000)

        // 20 ms a call of 16 chunks, 8 at a time: about a second for the whole vault.
        let embedder = BatchEmbedder(delay: 0.02)
        let enricher = IndexEnricher(vault: env.vault, index: index, embedder: embedder, extractor: nil)
        let started = Date()
        let task = Task { try await enricher.run() }
        var searches = 0
        while try await !index.embeddingStatus().isComplete {
            let searched = Date()
            let hits = try await index.search("řetěz", limit: 20)
            #expect(Date().timeIntervalSince(searched) < 2)
            #expect(hits.count == 20)
            searches += 1
            try await Task.sleep(for: .milliseconds(50))
        }
        let report = try await task.value
        #expect(report.embeddedChunks == chunks)
        #expect(Date().timeIntervalSince(started) < 30)
        #expect(searches > 0)
    }
}

#if canImport(NaturalLanguage)
/// How ``SystemTextEmbedder`` puts texts into calls of the model.
@Suite struct PackingTests {
    private func text(_ length: Int) -> String { String(repeating: "a", count: length) }

    @Test func callsStayWithinTheLimitAndEveryTextIsInOne() {
        let lengths = [300, 120, 200, 50, 400, 90, 260, 10, 600, 700, 30]
        let texts = lengths.map(text)
        let groups = SystemTextEmbedder.groups(texts)
        #expect(groups.flatMap { $0 }.sorted() == Array(texts.indices))
        for group in groups {
            #expect(group == group.sorted())  // the texts keep their order
            let length = group.map { lengths[$0] }.reduce(0, +) + 2 * (group.count - 1)
            #expect(group.count == 1 || length <= SystemTextEmbedder.packCharacters)
        }
        // Full calls: fewer calls than texts, and a text longer than a call goes alone.
        #expect(groups.count < texts.count)
        #expect(groups.contains([9]))
    }

    @Test func textsWithoutLettersAreLeftOut() {
        let groups = SystemTextEmbedder.groups(["Kolo", "  ", "…!?", "Zahrada 2"])
        #expect(groups == [[0, 3]])
    }
}
#endif
