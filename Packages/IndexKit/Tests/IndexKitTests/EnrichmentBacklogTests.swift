import Foundation
import GRDB
import Testing
import VaultKit

@testable import IndexKit

/// The work that cannot be done must not stay in the backlog, or the status bar shows "n of m" for ever (#566).
@Suite struct EnrichmentBacklogTests {
    let env: TestVault
    let index: VaultIndex
    let embedder = FakeEmbedder()

    init() async throws {
        env = try TestVault()
        try env.write("Kolo.md", "# Kolo\n\nOprava kola a servis řetězu.\n\n## Čísla\n\n1234 5678\n")
        try env.write("Obrazky.md", "# Obrázky\n\n![[scan.png]] a ![[azasekly.png]] a ![[rozbity.png]]\n")
        try env.writeData("attachments/scan.png", Data([0x89, 0x50]))
        try env.writeData("attachments/azasekly.png", Data([0x89, 0x51]))
        try env.writeData("attachments/rozbity.png", Data([0x89, 0x52]))
        index = try env.openIndex()
        try await VaultIndexer(vault: env.vault, index: index).sync()
    }

    private func enricher(
        embedder: (any TextEmbedder)?, extractor: (any AttachmentTextExtractor)? = nil, timeout: TimeInterval = 120
    ) -> IndexEnricher {
        var configuration = IndexEnricher.Configuration()
        configuration.attachmentTimeout = timeout
        configuration.attachmentGrace = 4
        return IndexEnricher(
            vault: env.vault, index: index, embedder: embedder, extractor: extractor, configuration: configuration)
    }

    @Test func aChunkTheEmbedderRefusesLeavesTheBacklogAndIsNotTriedAgain() async throws {
        embedder.failing = "1234"
        let report = try await enricher(embedder: embedder).run()
        #expect(report.failedChunks == 1)
        #expect(try await index.enrichmentBacklog().chunks == 0)
        // Another run does not try it again.
        let calls = embedder.callCount
        let second = try await enricher(embedder: embedder).run()
        #expect(embedder.callCount == calls)
        #expect(second.failedChunks == 0)
        #expect(try await index.enrichmentBacklog().chunks == 0)
    }

    @Test func aRefusedChunkIsTriedAgainWhenItsNoteChangesOrTheModelDoes() async throws {
        embedder.failing = "1234"
        try await enricher(embedder: embedder).run()
        // The note changes: the new chunk is tried, now it works.
        embedder.failing = nil
        try env.write("Kolo.md", "# Kolo\n\nOprava kola a servis řetězu.\n\n## Čísla\n\n1234 5678 9\n")
        try await VaultIndexer(vault: env.vault, index: index).sync()
        #expect(try await index.enrichmentBacklog().chunks > 0)
        try await enricher(embedder: embedder).run()
        #expect(try await index.enrichmentBacklog().chunks == 0)

        // Another model gets a second chance at a chunk the first refused.
        let other = FakeEmbedder(modelID: "fake.2")
        other.failing = "1234"
        try await enricher(embedder: other).run()
        #expect(try await index.enrichmentBacklog().chunks == 0)
        let third = FakeEmbedder(modelID: "fake.3")
        let report = try await enricher(embedder: third).run()
        #expect(report.failedChunks == 0)
        #expect(report.embeddedChunks == (try await index.embeddingStatus().chunks))
    }

    @Test func whatTheDeviceCannotDoIsNotCounted() async throws {
        let all = try await index.enrichmentBacklog()
        #expect(all.chunks > 0 && all.attachments == 3)
        let none = try await index.enrichmentBacklog(chunks: false, attachments: false)
        #expect(none.isEmpty)
        #expect(try await index.enrichmentBacklog(chunks: false).attachments == 3)
        #expect(try await index.enrichmentBacklog(attachments: false).chunks == all.chunks)
    }

    @Test func anExtractorThatNeverReturnsDoesNotBlockTheRun() async throws {
        let extractor = HangingExtractor(hanging: "azasekly.png", failing: "rozbity.png")
        defer { extractor.release() }
        let report = try await enricher(embedder: nil, extractor: extractor, timeout: 4).run()
        #expect(report.attachmentsRead == 3)
        let backlog = try await index.enrichmentBacklog()
        #expect(backlog.attachments == 0)
        let stuck = try await index.scalar(
            "SELECT count(*) FROM attachment_text WHERE source = 'error' AND path_key LIKE '%azasekly%'")
        #expect(stuck == 1)
        // The files after the one that hung were read.
        let read = try await index.scalar("SELECT count(*) FROM attachment_text WHERE text = 'text'")
        let rows = try await index.scalar("SELECT count(*) FROM attachment_text")
        #expect(read == 1, "\(rows) rows")
        // Neither the file that hung nor the one that failed is read again.
        let calls = extractor.calls
        try await enricher(embedder: nil, extractor: extractor, timeout: 4).run()
        #expect(extractor.calls == calls)
    }
}

/// An extractor that does not come back for one file (as Vision or PDFKit sometimes do) and throws for another.
final class HangingExtractor: AttachmentTextExtractor, @unchecked Sendable {
    private let hanging: String
    private let hangingPrefix: String?
    private let failing: String
    private let lock = NSLock()
    private let gate = DispatchSemaphore(value: 0)
    private var count = 0

    init(hanging: String, failing: String) {
        self.hanging = hanging
        hangingPrefix = nil
        self.failing = failing
    }

    /// Hangs on every file whose name starts with `hangingPrefix`.
    init(hangingPrefix: String, failing: String) {
        hanging = ""
        self.hangingPrefix = hangingPrefix
        self.failing = failing
    }

    var calls: Int { lock.withLock { count } }
    func release() { gate.signal() }

    func extractText(from url: URL, kind: String, control: ExtractionControl) throws -> ExtractedText? {
        lock.withLock { count += 1 }
        let name = url.lastPathComponent
        if name == hanging || hangingPrefix.map(name.hasPrefix) == true { gate.wait() }  // ignores `control`
        if name == failing { throw EmbeddingError("cannot read") }
        return ExtractedText(source: "ocr", text: "text")
    }
}
