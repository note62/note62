import Foundation
import GRDB
import Testing
import VaultKit

@testable import IndexKit

/// Embeddings, the semantic search and the merge with the full text (docs/17), with a fake embedder so that the
/// results do not depend on a model of the system.
@Suite struct SemanticSearchTests {
    let env: TestVault
    let index: VaultIndex
    let indexer: VaultIndexer
    let embedder = FakeEmbedder()

    init() async throws {
        env = try TestVault(copying: TestVault.sampleVault)
        index = try env.openIndex()
        indexer = VaultIndexer(vault: env.vault, index: index)
        try await indexer.sync()
    }

    private func enricher(_ embedder: (any TextEmbedder)?, batch: Int = 32) -> IndexEnricher {
        var configuration = IndexEnricher.Configuration()
        configuration.embeddingBatchSize = batch
        return IndexEnricher(
            vault: env.vault, index: index, embedder: embedder, extractor: nil, configuration: configuration)
    }

    // MARK: Embedding

    @Test func chunksAreWrittenWithTheNotesAndEmbeddedLater() async throws {
        let status = try await index.embeddingStatus()
        #expect(status.chunks > 20)
        #expect(status.embedded == 0)
        #expect(status.modelID == nil)

        let report = try await enricher(embedder).run()
        #expect(report.embeddedChunks == status.chunks)
        let done = try await index.embeddingStatus()
        #expect(done.isComplete)
        #expect(done.modelID == "fake.1")
        #expect(done.embedded == status.chunks)
        #expect(try await enricher(embedder).run().embeddedChunks == 0)
    }

    @Test func aChangedParagraphIsEmbeddedAgainAndTheRestKeepsItsVectors() async throws {
        try await enricher(embedder).run()
        let before = embedder.callCount
        var text = try String(contentsOfFile: env.path("Projects/Kolo/Servis kola.md"), encoding: .utf8)
        text = text.replacingOccurrences(
            of: "Rám i vidlice mají pětiletou záruku", with: "Rám i vidlice mají desetiletou záruku")
        try env.write("Projects/Kolo/Servis kola.md", text)
        try await indexer.apply([.changed("Projects/Kolo/Servis kola.md")])
        let pending = try await index.embeddingStatus()
        #expect(pending.chunks - pending.embedded == 1)
        try await enricher(embedder).run()
        #expect(embedder.callCount - before == 1)
        #expect(try await index.embeddingStatus().isComplete)
    }

    @Test func aNewModelDropsTheOldVectors() async throws {
        try await enricher(embedder).run()
        let chunks = try await index.embeddingStatus().chunks
        let other = FakeEmbedder(modelID: "fake.2")
        // Until the new vectors exist, the old ones are not compared with a query of the new model.
        #expect(try await index.semanticSearch("oprava kola", embedder: other).isEmpty)
        let report = try await enricher(other).run()
        #expect(report.embeddedChunks == chunks)
        let status = try await index.embeddingStatus()
        #expect(status.modelID == "fake.2")
        #expect(status.embedded == chunks)
        #expect(try await index.semanticSearch("oprava kola", embedder: embedder).isEmpty)
        #expect(!(try await index.semanticSearch("oprava kola", embedder: other)).isEmpty)
    }

    @Test func aChunkThatCannotBeEmbeddedDoesNotStopTheRest() async throws {
        embedder.failing = "Zahrada"
        let report = try await enricher(embedder, batch: 3).run()
        #expect(report.failedChunks > 0)
        let status = try await index.embeddingStatus()
        #expect(status.embedded == status.chunks - report.failedChunks)
        #expect(!(try await index.semanticSearch("oprava kola", embedder: embedder)).isEmpty)
    }

    @Test func aCancelledRunLeavesWhatIsDoneAndTheNextOneContinues() async throws {
        // The embedder cancels the run in the middle (after 5 chunks, in batches of 2).
        await #expect(throws: CancellationError.self) {
            try await enricher(CancelAfter(embedder, calls: 5), batch: 2).run()
        }
        let partial = try await index.embeddingStatus()
        #expect(partial.embedded == 4)
        try await enricher(embedder).run()
        #expect(try await index.embeddingStatus().isComplete)
    }

    // MARK: Ranking

    @Test func semanticSearchFindsWhatTheWordsDoNot() async throws {
        try await enricher(embedder).run()
        // No note says "bicyklu", the full text finds nothing.
        #expect(try await index.search("oprava bicyklu").isEmpty)
        let hits = try await index.semanticSearch("oprava bicyklu", embedder: embedder, limit: 5)
        let top = try #require(hits.first)
        #expect(top.note.path.hasPrefix("Projects/Kolo/") || top.note.path.hasPrefix("Areas/"))
        #expect(hits.prefix(3).allSatisfy { !$0.note.path.contains("Zahrada") })
        #expect(top.similarity > 0.5)
        #expect(!top.text.isEmpty)
        let garden = try await index.semanticSearch("zalévat rajčata", embedder: embedder, limit: 3)
        #expect(garden.first?.note.path == "Projects/Zahrada/Plan.md")
    }

    @Test func oneHitPerNoteWithItsBestChunkAndLine() async throws {
        try await enricher(embedder).run()
        let hits = try await index.semanticSearch("záruka rám vidlice servis kola", embedder: embedder, limit: 50)
        #expect(Set(hits.map(\.note.id)).count == hits.count)
        let servis = try #require(hits.first { $0.note.path == "Projects/Kolo/Servis kola.md" })
        #expect(servis.line >= 0)
        #expect(servis.heading != nil)
        #expect(hits.map(\.similarity) == hits.map(\.similarity).sorted(by: >))
    }

    @Test func aFilteredSearchGivesTheSameHitsAsAnUnfilteredOneWithoutTheRefusedNotes() async throws {
        for number in 0..<12 {
            let folder = number % 3 == 0 ? "Skryte" : "Videt"
            try env.write("\(folder)/S\(number).md", "# Servis \(number)\n\nServis kola cislo \(number), servis.\n")
        }
        try await indexer.sync()
        let allow: @Sendable (String) -> Bool = { !$0.hasPrefix("Skryte/") }
        let everything = try await index.search("servis", limit: 500)
        let expected = everything.filter { allow($0.note.path) }
        #expect(expected.count < everything.count)
        let filtered = try await index.search("servis", limit: 500, allow: allow)
        #expect(filtered.map(\.note.path) == expected.map(\.note.path))
        // The accepted hits have their snippets, the same as without the filter.
        #expect(filtered.map(\.snippet) == expected.map(\.snippet))
        #expect(filtered.allSatisfy { !$0.snippet.highlights.isEmpty })
        // The limit and the offset count accepted notes only.
        let page = try await index.search("servis", limit: 3, offset: 2, allow: allow)
        #expect(page.map(\.note.path) == expected.dropFirst(2).prefix(3).map(\.note.path))
        #expect(page.map(\.snippet) == expected.dropFirst(2).prefix(3).map(\.snippet))
    }

    @Test func refusedNotesDoNotUseUpTheDepthOfTheLists() async throws {
        // Sixty notes about bicycles in a refused folder rank above the one in the allowed folder.
        for number in 0..<60 {
            try env.write(
                "Skryte/K\(number).md",
                "# Servis kola \(number)\n\nServis kola, oprava kola, brzdy kola, servis kola.\n")
        }
        // The visible note matches worse by the words and by the meaning (another topic is mixed in).
        try env.write("Videt/Kolo.md", "# Poznamka\n\nServis kola. Zahrada rajcata okurky zalevat sazet zelenina.\n")
        try await indexer.sync()
        try await enricher(embedder).run()
        let allow: @Sendable (String) -> Bool = { !$0.hasPrefix("Skryte/") }
        // Without the filter the visible note is beyond the depth of the lists (50), so only reading past the
        // refused notes finds it.
        let unfiltered = try await index.semanticSearch("servis kola", embedder: embedder, limit: 50)
        #expect(!unfiltered.contains { $0.note.path == "Videt/Kolo.md" })
        let unfilteredText = try await index.search("servis kola", limit: 50)
        #expect(!unfilteredText.contains { $0.note.path == "Videt/Kolo.md" })
        let semantic = try await index.semanticSearch("servis kola", embedder: embedder, limit: 1, allow: allow)
        #expect(semantic.count == 1 && semantic.allSatisfy { !$0.note.path.hasPrefix("Skryte/") })
        let hybrid = try await index.hybridSearch(
            "servis kola", embedder: embedder, mode: .semantic, limit: 1, allowNote: allow)
        #expect(hybrid.count == 1 && hybrid.allSatisfy { !$0.note.path.hasPrefix("Skryte/") })
        let exact = try await index.hybridSearch("servis kola", embedder: nil, mode: .exact, limit: 1, allowNote: allow)
        #expect(exact.count == 1 && exact.allSatisfy { !$0.note.path.hasPrefix("Skryte/") })
    }

    @Test func theFolderLimitsTheSemanticSearch() async throws {
        try await enricher(embedder).run()
        let hits = try await index.semanticSearch(
            "oprava kola", embedder: embedder, limit: 50, folder: "Projects/Zahrada")
        #expect(!hits.isEmpty)
        #expect(hits.allSatisfy { $0.note.path.hasPrefix("Projects/Zahrada/") })
    }

    @Test func hybridPutsANoteFoundByBothListsFirst() async throws {
        try await enricher(embedder).run()
        let fulltextOnly = try await index.hybridSearch("servis kola", embedder: nil, mode: .exact)
        #expect(fulltextOnly.allSatisfy { $0.sources == .fulltext })
        let hybrid = try await index.hybridSearch("servis kola", embedder: embedder)
        let top = try #require(hybrid.first)
        #expect(top.sources.contains(.fulltext) && top.sources.contains(.semantic))
        // (Two notes are first in one list and second in the other: the same score.)
        #expect(hybrid.prefix(2).map(\.note.path).contains("Projects/Kolo/Servis kola.md"))
        #expect(hybrid.prefix(2).allSatisfy { $0.sources.isSuperset(of: [.fulltext, .semantic]) })
        // Notes only found by the meaning follow.
        #expect(hybrid.contains { $0.sources == .semantic })
        // The words of the text are what the snippet shows.
        #expect(!top.snippet.highlights.isEmpty)
        #expect(hybrid.map(\.score) == hybrid.map(\.score).sorted(by: >))
        #expect(Set(hybrid.map(\.note.id)).count == hybrid.count)
    }

    @Test func hybridFindsByMeaningWhenTheWordsMissAndKeepsTheLine() async throws {
        try await enricher(embedder).run()
        let hits = try await index.hybridSearch("oprava bicyklu", embedder: embedder, limit: 10)
        #expect(!hits.isEmpty)
        #expect(hits.allSatisfy { $0.sources == .semantic })
        #expect(hits.allSatisfy { $0.line != nil && $0.snippet.highlights.isEmpty && !$0.snippet.text.isEmpty })
    }

    @Test func hybridWorksWhileTheEmbeddingsAreStillBeingMade() async throws {
        // Nothing embedded yet: the full text answers.
        let early = try await index.hybridSearch("servis", embedder: embedder)
        #expect(!early.isEmpty)
        #expect(early.allSatisfy { $0.sources == .fulltext })
        let fulltext = try await index.search("servis").map(\.note.path)
        #expect(early.map(\.note.path) == fulltext)
        // Part of the notes embedded.
        let cancelling = CancelAfter(embedder, calls: 8)
        _ = try? await enricher(cancelling, batch: 2).run()
        let partial = try await index.embeddingStatus()
        #expect(partial.embedded > 0 && partial.embedded < partial.chunks)
        #expect(!(try await index.hybridSearch("servis", embedder: embedder)).isEmpty)
    }

    @Test func aQueryTheModelCannotEmbedStillFindsByWords() async throws {
        try await enricher(embedder).run()
        // "→" has no word the fake (nor NLContextualEmbedding) can embed: the search does not fail with it.
        let hybrid = try await index.hybridSearch("→", embedder: embedder)
        #expect(hybrid.allSatisfy { $0.sources == .fulltext })
        try env.write("Sipka.md", "# Šipka\n\nOdkaz → tam.\n")
        try await indexer.apply([.changed("Sipka.md")])
        _ = try await index.hybridSearch("šipka →", embedder: embedder)
        // Only by meaning there is nothing to give.
        #expect(try await index.hybridSearch("→", embedder: embedder, mode: .semantic).isEmpty)
    }

    @Test func semanticModeNeedsAnEmbedder() async throws {
        await #expect(throws: IndexError.self) { try await index.hybridSearch("kolo", embedder: nil, mode: .semantic) }
        try await enricher(embedder).run()
        let hits = try await index.hybridSearch("oprava kola", embedder: embedder, mode: .semantic, limit: 5)
        #expect(!hits.isEmpty)
        #expect(hits.allSatisfy { $0.sources == .semantic })
    }

    @Test func paginationByLimitGivesAPrefixOfTheLongerList() async throws {
        try await enricher(embedder).run()
        let long = try await index.hybridSearch("kolo servis", embedder: embedder, limit: 20).map(\.note.path)
        let short = try await index.hybridSearch("kolo servis", embedder: embedder, limit: 5).map(\.note.path)
        #expect(short == Array(long.prefix(5)))
    }

    // MARK: Locked notes and removal

    @Test func aLockedNoteLeavesTheSemanticIndex() async throws {
        let secret = "tajnykolibrikovyplan"
        try env.write("Secret.md", "# Plán\n\nOprava kola, \(secret).\n")
        try await indexer.apply([.changed("Secret.md")])
        try await enricher(embedder).run()
        #expect(
            try await index.semanticSearch("oprava kola", embedder: embedder, limit: 100).contains {
                $0.note.path == "Secret.md"
            })
        let withSecret = try await index.scalar("SELECT count(*) FROM chunk_vectors")

        // Locking turns the file into `Secret.md.n62lock`: the note is gone from the index, the lock file is not a note.
        try env.remove("Secret.md")
        try env.write("Secret.md.n62lock", "N62LOCK 1\n{}\nAAAA\n")
        try await indexer.apply([.changed("Secret.md"), .changed("Secret.md.n62lock")])
        #expect(try await index.note(atPath: "Secret.md") == nil)
        #expect(
            try await index.semanticSearch("oprava kola", embedder: embedder, limit: 100).allSatisfy {
                $0.note.path != "Secret.md"
            })
        #expect(try await index.scalar("SELECT count(*) FROM chunk_vectors") < withSecret)
        #expect(try await index.scalar("SELECT count(*) FROM chunks WHERE text LIKE '%\(secret)%'") == 0)
        #expect(
            try await index.scalar(
                "SELECT count(*) FROM chunks c LEFT JOIN notes n ON n.id = c.note_id WHERE n.id IS NULL") == 0)
        try await index.scrub()
        for name in try FileManager.default.contentsOfDirectory(atPath: env.indexDirectory.path) {
            let data = try Data(contentsOf: env.indexDirectory.appendingPathComponent(name))
            #expect(data.range(of: Data(secret.utf8)) == nil, "\(name) still has the text")
        }
        // No chunk is ever made from a file that is not a note.
        try await enricher(embedder).run()
        #expect(try await index.embeddingStatus().isComplete)
    }

    @Test func eraseAndRemovalDropChunks() async throws {
        try await enricher(embedder).run()
        try env.remove("Projects/Zahrada/Plan.md")
        try await indexer.sync()
        #expect(
            try await index.semanticSearch("zalévat rajčata", embedder: embedder, limit: 50).allSatisfy {
                $0.note.path != "Projects/Zahrada/Plan.md"
            })
        try await index.erase()
        let status = try await index.embeddingStatus()
        #expect(status.chunks == 0 && status.embedded == 0)
    }

    // MARK: Schema

    @Test func anIndexFromBeforeTheSemanticSearchIsMigratedNotRebuilt() async throws {
        let note = try #require(try await index.note(atPath: "Uvod.md"))
        try await index.write { db in
            for table in ["chunk_failures", "chunk_vectors", "chunks", "attachment_fts", "attachment_text"] {
                try db.execute(sql: "DROP TABLE \(table)")
            }
            try db.execute(sql: "DROP INDEX links_attachment")
            try db.execute(sql: "DELETE FROM grdb_migrations WHERE identifier IN ('v2', 'v3')")
        }
        try index.pool.close()

        let reopened = try env.openIndex()
        #expect(!reopened.wasRebuilt)
        // The notes (and their identities) are kept, the new tables are there and empty.
        #expect(try await reopened.note(atPath: "Uvod.md")?.id == note.id)
        #expect(try await reopened.embeddingStatus().chunks == 0)
        // The first run after the migration reads the notes again for their chunks, whatever their mtime says.
        let again = VaultIndexer(vault: env.vault, index: reopened)
        let report = try await again.sync()
        #expect(report.updated == (try await reopened.stats().notes))
        #expect(try await reopened.embeddingStatus().chunks > 20)
        // ... once.
        #expect(try await again.sync().changedAnything == false)
        #expect(try await reopened.scalar("SELECT count(*) FROM meta WHERE key = 'chunksPending'") == 0)
        #expect(try await reopened.note(atPath: "Uvod.md")?.id == note.id)
    }
}

/// An embedder that cancels the task running it after a number of calls, to stop a run in the middle.
final class CancelAfter: TextEmbedder, @unchecked Sendable {
    private let base: any TextEmbedder
    private let limit: Int
    private let lock = NSLock()
    private var calls = 0

    init(_ base: any TextEmbedder, calls: Int) {
        self.base = base
        limit = calls
    }

    var modelID: String { base.modelID }
    var dimension: Int { base.dimension }

    func embed(_ text: String) throws -> [Float] {
        let number = lock.withLock { () -> Int in
            calls += 1
            return calls
        }
        if number > limit { throw CancellationError() }
        return try base.embed(text)
    }
}
