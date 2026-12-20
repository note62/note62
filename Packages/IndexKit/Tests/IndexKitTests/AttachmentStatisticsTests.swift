import Foundation
import GRDB
import Testing
import VaultKit

@testable import IndexKit

/// What the reading of attachments reports (#908): counts by kind, words, files left out and the time of the run.
private struct SourceExtractor: AttachmentTextExtractor {
    struct Failure: Error {}
    /// File name → source and text; a name that is not here makes the extractor throw.
    var found: [String: (source: String, text: String)]

    func extractText(from url: URL, kind: String, control: ExtractionControl) throws -> ExtractedText? {
        guard let entry = found[url.lastPathComponent] else { throw Failure() }
        return ExtractedText(source: entry.source, text: entry.text)
    }
}

@Suite struct AttachmentStatisticsTests {
    let env: TestVault
    let index: VaultIndex

    init() async throws {
        env = try TestVault()
        try env.write("A.md", "# A\n\n![[foto.png]] ![[text.pdf]] ![[sken.pdf]] ![[rozbite.png]] ![[velke.pdf]]\n")
        try env.writeData("attachments/foto.png", Data([1, 2, 3]))
        try env.writeData("attachments/text.pdf", Data([1, 2, 4]))
        try env.writeData("attachments/sken.pdf", Data([1, 2, 5]))
        try env.writeData("attachments/rozbite.png", Data([1, 2, 6]))
        try env.writeData("attachments/velke.pdf", Data(count: 64))
        index = try env.openIndex()
        try await VaultIndexer(vault: env.vault, index: index).sync()
    }

    private func read(limit: Int = 32) async throws {
        var configuration = IndexEnricher.Configuration()
        configuration.maxAttachmentBytes = limit
        configuration.modelWarmup = AttachmentModelWarmup()
        let extractor = SourceExtractor(found: [
            "foto.png": ("ocr", "Faktura číslo 4711\nsplatná v lednu"),
            "text.pdf": ("pdf-text", "Záruční list kola"),
            "sken.pdf": ("pdf-ocr", "Smlouva o dílo"),
            "velke.pdf": ("pdf-text", "nikdy se nepřečte"),
        ])
        try await IndexEnricher(
            vault: env.vault, index: index, embedder: nil, extractor: extractor, configuration: configuration
        ).run()
    }

    @Test func countsFilesWordsAndSkippedFiles() async throws {
        let before = Date()
        try await read()
        let stats = try await index.attachmentStatistics(maxBytes: 32)
        #expect(stats.pdfsWithText == 1)
        #expect(stats.scannedPDFs == 1)
        #expect(stats.images == 1)
        #expect(stats.words == 6 + 3 + 3)
        #expect(stats.tooLarge == 1)
        #expect(stats.failed == 1)
        let last = try #require(stats.lastRun)
        #expect(last >= before.addingTimeInterval(-1) && last <= Date())
    }

    @Test func aVaultThatWasNotReadHasNothingToReport() async throws {
        let stats = try await index.attachmentStatistics(maxBytes: 32)
        #expect(stats == VaultIndex.AttachmentStatistics())
    }

    @Test func switchingTheReadingOffForgetsTheStatistics() async throws {
        try await read()
        try await index.clearEnrichment(vectors: false, attachments: true)
        let stats = try await index.attachmentStatistics(maxBytes: 32)
        #expect(stats == VaultIndex.AttachmentStatistics())
    }

    /// A vault of the size of a real one: thousands of attachments with long texts. The numbers are in the PR.
    @Test(.timeLimit(.minutes(1)))
    func theStatisticsOfThousandsOfAttachmentsComeQuickly() async throws {
        let text = String(repeating: "slovo ", count: 1_500)  // 9 KB, 1 500 words
        let count = 3_000
        try await index.write { db in
            for number in 0..<count {
                let source = ["ocr", "pdf-text", "pdf-ocr"][number % 3]
                try IndexWriter.storeAttachmentText(
                    pathKey: "k\(number)", version: (1, 100), found: ExtractedText(source: source, text: text), db: db)
            }
        }
        let started = Date()
        let stats = try await index.attachmentStatistics(maxBytes: 1_000_000)
        let seconds = Date().timeIntervalSince(started)
        #expect(stats.images == 1_000 && stats.pdfsWithText == 1_000 && stats.scannedPDFs == 1_000)
        #expect(stats.words == count * 1_500)
        #expect(seconds < 1)
        print("attachmentStatistics: \(count) files, \(count * text.utf8.count / 1_000_000) MB of text, \(seconds) s")
    }

    @Test func wordsAreCountedByWhiteSpace() {
        #expect(ExtractedText(source: "ocr", text: "  a b\n\nc\td  ").wordCount == 4)
        #expect(ExtractedText(source: "ocr", text: "").wordCount == 0)
    }
}
