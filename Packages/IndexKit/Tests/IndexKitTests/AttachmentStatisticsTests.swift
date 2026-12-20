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
}

/// The statistics of a vault of the size of a real one: thousands of attachments. Apart from the suite above, which
/// indexes a vault in its `init`: that took 24 s when the whole package ran at once and over 60 s on the CI machine
/// (every test of a suite pays its `init`), and the limit of the test counts it. The statistics only read the counts,
/// not the text, so the rows are written straight into `attachment_text` in one transaction (the text and its
/// full-text index are not needed: building them for 27 MB took over a minute on the CI machine, #908).
@Suite struct AttachmentStatisticsSizeTests {
    let env: TestVault
    let index: VaultIndex

    init() throws {
        env = try TestVault()
        index = try env.openIndex()
    }

    /// The limit is not a measure of speed: the query took 0.011 s alone, 0.73 s when the whole package ran at once
    /// on a Mac and 1.5 s on the CI machine. It stays far over that and far under what reading the text of 5 000
    /// files, or a query that grows faster than the rows, would take, and it is the only limit besides the hang guard.
    static let queryLimit: TimeInterval = 10

    @Test(.timeLimit(.minutes(2)))
    func theStatisticsOfThousandsOfAttachmentsComeQuickly() async throws {
        let count = 5_000
        let begun = ContinuousClock.now
        try await index.write { db in
            let statement = try db.makeStatement(
                sql: "INSERT INTO attachment_text(path_key, mtime, size, source, text, words) VALUES (?,?,?,?,?,?)")
            for number in 0..<count {
                let source = ["ocr", "pdf-text", "pdf-ocr", "error", "none"][number % 5]
                // Files without text are over the limit of the query (1 MB).
                let size = source == "none" ? 5_000_000 : 9_000
                try statement.execute(arguments: ["k\(number)", 1.0, size, source, "", 1_500])
            }
        }
        let prepared = ContinuousClock.now - begun
        let started = Date()
        let stats = try await index.attachmentStatistics(maxBytes: 1_000_000)
        let seconds = Date().timeIntervalSince(started)
        print("AttachmentStatisticsSizeTests: \(count) rows, prepared in \(prepared), queried in \(seconds) s")
        #expect(stats.images == 1_000 && stats.pdfsWithText == 1_000 && stats.scannedPDFs == 1_000)
        #expect(stats.failed == 1_000 && stats.tooLarge == 1_000)
        #expect(stats.words == count * 1_500)
        #expect(seconds < Self.queryLimit)
    }

    /// An index made before the column `words` existed: the migration counts the stored text the way new rows are
    /// counted (pages of a PDF are joined by a blank line, tabs separate words too).
    @Test func theMigrationCountsTheWordsOfAttachmentsReadBefore() throws {
        let queue = try DatabaseQueue()
        let migrator = Schema.migrator()
        try migrator.migrate(queue, upTo: "v3")
        let texts = [
            (1, "pdf-text", "page one\n\npage two"), (2, "ocr", "a\tb\tc"), (3, "ocr", ""),
            (4, "text", "not counted here"),
        ]
        try queue.write { db in
            for (id, source, text) in texts {
                try db.execute(
                    sql: "INSERT INTO attachment_text(id, path_key, mtime, size, source, text) VALUES (?,?,?,?,?,?)",
                    arguments: [id, "k\(id)", 1.0, 10, source, text])
                if !text.isEmpty {
                    try db.execute(sql: "INSERT INTO attachment_fts(rowid, text) VALUES (?,?)", arguments: [id, text])
                }
            }
        }
        try migrator.migrate(queue)
        let words = try queue.read { db in
            try Row.fetchAll(db, sql: "SELECT id, words FROM attachment_text ORDER BY id").map { $0["words"] as Int }
        }
        #expect(words == [4, 3, 0, 0])
        #expect(words[0] == ExtractedText(source: "pdf-text", text: texts[0].2).wordCount)
    }

    @Test func wordsAreCountedByWhiteSpace() {
        #expect(ExtractedText(source: "ocr", text: "  a b\n\nc\td  ").wordCount == 4)
        #expect(ExtractedText(source: "ocr", text: "").wordCount == 0)
    }
}
