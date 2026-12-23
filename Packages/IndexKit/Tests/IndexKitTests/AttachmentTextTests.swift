import Foundation
import GRDB
import Testing
import VaultKit

@testable import IndexKit

/// The text of attachments (docs/17, "OCR obrázků a PDF"): what is stored and found does not depend on Vision, so
/// it is tested with a fake extractor; the real one is tested below where Vision and PDFKit exist.
struct FakeExtractor: AttachmentTextExtractor {
    var texts: [String: String]

    func extractText(from url: URL, kind: String, control: ExtractionControl) throws -> ExtractedText? {
        guard let text = texts[url.lastPathComponent] else { return nil }
        return ExtractedText(source: kind == "pdf" ? "pdf-text" : "ocr", text: text)
    }
}

@Suite struct AttachmentTextTests {
    let env: TestVault
    let index: VaultIndex
    let indexer: VaultIndexer

    init() async throws {
        env = try TestVault()
        try env.write("Faktury.md", "# Faktury\n\nZáloha a doklad: ![[scan.png]] a [[doklad.pdf]].\n")
        try env.write("Jiny/Druha.md", "# Druhá\n\n![[scan.png]]\n")
        try env.write("Sama.md", "# Bez příloh\n\nTady nic není.\n")
        try env.writeData("attachments/scan.png", Data([0x89, 0x50]))
        try env.writeData("attachments/doklad.pdf", Data([0x25, 0x50]))
        try env.writeData("attachments/hudba.m4a", Data([1]))
        index = try env.openIndex()
        indexer = VaultIndexer(vault: env.vault, index: index)
        try await indexer.sync()
    }

    private func enricher(_ texts: [String: String]) -> IndexEnricher {
        IndexEnricher(vault: env.vault, index: index, embedder: nil, extractor: FakeExtractor(texts: texts))
    }

    private func enricherWith(_ extractor: any AttachmentTextExtractor) -> IndexEnricher {
        IndexEnricher(vault: env.vault, index: index, embedder: nil, extractor: extractor)
    }

    /// #1131: a file that is only a placeholder is read once it is downloaded.
    @Test func anAttachmentThatIsNotDownloadedWaitsToBeRead() async throws {
        try env.move("attachments/scan.png", "attachments/.scan.png.icloud")
        let extractor = ["scan.png": "Faktura 4711"]
        #expect(try await enricher(extractor).run().attachmentsRead == 1)  // the PDF
        try env.move("attachments/.scan.png.icloud", "attachments/scan.png")
        #expect(try await enricher(extractor).run().attachmentsRead == 1)
        #expect(try await index.searchAttachments("4711").count == 1)
    }

    @Test func textOfImagesAndPDFsIsFoundWithTheNotesThatUseThem() async throws {
        let report = try await enricher([
            "scan.png": "Faktura číslo 4711 splatná v lednu", "doklad.pdf": "Záruční list kola",
        ]).run()
        #expect(report.attachmentsRead == 2)  // the audio file is not read
        let hits = try await index.searchAttachments("faktura 4711")
        let hit = try #require(hits.first)
        #expect(hit.attachment.path == "attachments/scan.png")
        #expect(hit.notes.map(\.path) == ["Faktury.md", "Jiny/Druha.md"])
        #expect(hit.snippet.highlights.count == 2)
        #expect(try await index.searchAttachments("zarucni list").first?.attachment.path == "attachments/doklad.pdf")
        #expect(try await index.searchAttachments("hudba").isEmpty)
        // A folder limits the notes that use the file, not the file.
        let inFolder = try await index.searchAttachments("faktura", folder: "Jiny")
        #expect(inFolder.first?.notes.map(\.path) == ["Jiny/Druha.md"])
        #expect(try await index.searchAttachments("faktura", folder: "Sama.md").isEmpty)
    }

    @Test func aNoteThatUsesTheAttachmentIsAHitWithTheTextOfTheAttachment() async throws {
        try await enricher(["scan.png": "Faktura číslo 4711"]).run()
        let hits = try await index.hybridSearch("4711")
        #expect(hits.map(\.note.path) == ["Faktury.md", "Jiny/Druha.md"])
        let first = try #require(hits.first)
        #expect(first.attachment == "attachments/scan.png")
        #expect(first.sources == .attachment)
        #expect(first.snippet.text.contains("4711") && !first.snippet.highlights.isEmpty)
        // The words in the note itself are shown before the words of the attachment.
        try env.write("Sama.md", "# Bez příloh\n\nČíslo 4711 je i tady.\n")
        try await indexer.apply([.changed("Sama.md")])
        let both = try await index.hybridSearch("4711")
        #expect(Set(both.map(\.note.path)) == ["Faktury.md", "Jiny/Druha.md", "Sama.md"])
        #expect(both.first { $0.note.path == "Sama.md" }?.attachment == nil)
    }

    @Test func aFileIsReadOnceAndAgainWhenItChanges() async throws {
        let first = try await enricher(["scan.png": "alfa"]).run()
        #expect(first.attachmentsRead == 2)  // doklad.pdf has no text for this extractor: recorded as empty
        #expect(try await enricher(["scan.png": "alfa"]).run().attachmentsRead == 0)
        try env.writeData("attachments/scan.png", Data([0x89, 0x50, 0x4E]))
        try await indexer.sync()
        #expect(try await index.searchAttachments("alfa").isEmpty)  // stale text is gone at once
        let again = try await enricher(["scan.png": "beta"]).run()
        #expect(again.attachmentsRead == 1)
        #expect(try await index.searchAttachments("beta").count == 1)
        #expect(try await index.searchAttachments("alfa").isEmpty)
    }

    @Test func theTextGoesWithTheFile() async throws {
        try await enricher(["scan.png": "gama"]).run()
        try env.remove("attachments/scan.png")
        try await indexer.sync()
        #expect(try await index.searchAttachments("gama").isEmpty)
        #expect(try await index.scalar("SELECT count(*) FROM attachment_text WHERE path_key LIKE '%scan.png'") == 0)
    }

    @Test func aLockedAttachmentIsNeverRead() async throws {
        // Locking encrypts the file in place (`scan.png.n62lock`); the extractor must never be asked for it.
        try env.remove("attachments/scan.png")
        try env.writeData("attachments/scan.png.n62lock", Data("N62LOCK 1\n".utf8))
        try await indexer.sync()
        let spy = SpyExtractor()
        let report = try await IndexEnricher(vault: env.vault, index: index, embedder: nil, extractor: spy).run()
        #expect(report.attachmentsRead == 1)  // only doklad.pdf
        #expect(spy.names == ["doklad.pdf"])
    }

    @Test func aNoteWithSeveralMatchingAttachmentsCountsOnceAtTheBestOne() async throws {
        try env.write("Dve.md", "# Dvě\n\n![[a.png]] ![[b.png]]\n")
        try env.write("Jedna.md", "# Jedna\n\n![[c.png]]\n")
        for name in ["a", "b", "c"] { try env.writeData("attachments/\(name).png", Data([1, 2, 3])) }
        try await indexer.sync()
        try await enricher([
            "a.png": "zebra zebra zebra zebra", "b.png": "zebra", "c.png": "zebra zebra zebra",
        ]).run()
        let hits = try await index.hybridSearch("zebra")
        // Without the best-position rule "Dvě" would have two entries of the list and win over "Jedna".
        #expect(hits.map(\.note.path).filter { $0 == "Dve.md" }.count == 1)
        #expect(hits.first { $0.note.path == "Dve.md" }?.attachment == "attachments/a.png")
        let scores = hits.map(\.score)
        #expect(scores == scores.sorted(by: >))
        #expect(
            try #require(hits.first { $0.note.path == "Dve.md" }).score
                >= (try #require(hits.first { $0.note.path == "Jedna.md" }).score))
    }

    @Test func onlyFilesThatANoteUsesAreRead() async throws {
        try env.writeData("attachments/sirotek.png", Data([1, 2]))
        try await indexer.sync()
        let spy = SpyExtractor()
        try await IndexEnricher(vault: env.vault, index: index, embedder: nil, extractor: spy).run()
        #expect(spy.names == ["doklad.pdf", "scan.png"])  // sirotek.png is used by no note
    }

    @Test func theEnricherAlsoForgetsTextNobodyUsesAndScrubs() async throws {
        // An index from before the indexer did it itself: text of a file that no note uses.
        try env.writeData("attachments/sirotek.png", Data([1, 2]))
        try await indexer.sync()
        try await index.write { db in
            let row = try #require(
                try Row.fetchOne(db, sql: "SELECT path_key, mtime, size FROM attachments WHERE name = 'sirotek.png'"))
            try IndexWriter.storeAttachmentText(
                pathKey: row["path_key"], version: (mtime: row["mtime"], size: row["size"]),
                found: ExtractedText(source: "ocr", text: "osirelytext"), db: db)
        }
        let report = try await enricher([:]).run()
        #expect(report.attachmentTextsRemoved == 1)
        #expect(try await index.searchAttachments("osirelytext").isEmpty)
    }

    private func mark(_ source: String) async throws {
        try await index.write { db in
            let row = try #require(
                try Row.fetchOne(
                    db, sql: "SELECT path_key, mtime, size FROM attachments WHERE path = 'attachments/scan.png'"))
            try IndexWriter.storeAttachmentText(
                pathKey: row["path_key"], version: (mtime: row["mtime"], size: row["size"]),
                found: ExtractedText(source: source, text: ""), db: db)
        }
    }

    @Test func aFileThatTookTheProcessDownTwiceIsNotReadAgain() async throws {
        // `pending:<run>:<attempt>` is written before a file is read; what another run left means the process died.
        try await mark("pending:another-run:2")
        let spy = SpyExtractor()
        try await IndexEnricher(vault: env.vault, index: index, embedder: nil, extractor: spy).run()
        #expect(spy.names == ["doklad.pdf"])
        #expect(try await index.scalar("SELECT count(*) FROM attachment_text WHERE source LIKE 'pending%'") == 0)
        #expect(try await index.scalar("SELECT count(*) FROM attachment_text WHERE source = 'none'") == 1)
    }

    @Test func aFileThatTookTheProcessDownOnceGetsOneMoreTry() async throws {
        try await mark("pending:another-run:1")
        let spy = SpyExtractor()
        try await IndexEnricher(vault: env.vault, index: index, embedder: nil, extractor: spy).run()
        #expect(spy.names == ["doklad.pdf", "scan.png"])
    }

    @Test func aCancelledReadLeavesTheFileInTheQueue() async throws {
        let blocking = BlockingExtractor()
        let first = enricherWith(blocking)
        let job = Task { try await first.run() }
        while !blocking.started { try await Task.sleep(for: .milliseconds(5)) }
        job.cancel()
        await #expect(throws: CancellationError.self) { try await job.value }
        // Nothing of the file is left that would make the next run skip it.
        #expect(try await index.scalar("SELECT count(*) FROM attachment_text WHERE source LIKE 'pending%'") == 0)
        let spy = SpyExtractor()
        try await IndexEnricher(vault: env.vault, index: index, embedder: nil, extractor: spy).run()
        #expect(spy.names == ["doklad.pdf", "scan.png"])
    }

    @Test func aMarkOfACancelledJobThatWasNotCleanedIsGivenBack() async throws {
        // The run that wrote it is this process: the file was not read, it is not "a file that crashes".
        try await mark("pending:\(IndexEnricher.runID):1")
        let spy = SpyExtractor()
        try await IndexEnricher(vault: env.vault, index: index, embedder: nil, extractor: spy).run()
        #expect(spy.names == ["doklad.pdf", "scan.png"])
    }

    @Test func theIndexerForgetsTheTextOfAFileAtOnceWhenTheLastNoteThatUsedItGoes() async throws {
        try await enricher(["scan.png": "tajnaslovokolibrik"]).run()
        try env.write("Faktury.md", "# Faktury\n\nBez příloh.\n")
        _ = try await indexer.apply([.changed("Faktury.md")])
        #expect(try await index.searchAttachments("tajnaslovokolibrik").count == 1)  // Druha.md still uses it
        try env.remove("Jiny/Druha.md")
        let report = try await indexer.apply([.changed("Jiny/Druha.md")])
        // No run of the enricher is needed (it may not run at all, or only after hours of reading).
        #expect(report.attachmentTextRemoved == 1)
        #expect(report.changedAnything)
        #expect(try await index.searchAttachments("tajnaslovokolibrik").isEmpty)
    }

    @Test func aRefusedAttachmentDoesNotTakeAPlaceOfTheOthers() async throws {
        try await enricher(["scan.png": "zebra zebra zebra", "doklad.pdf": "zebra"]).run()
        let all = try await index.searchAttachments("zebra", limit: 1)
        #expect(all.first?.attachment.path == "attachments/scan.png")
        let allowed = try await index.searchAttachments("zebra", limit: 1) { $0 != "attachments/scan.png" }
        #expect(allowed.map(\.attachment.path) == ["attachments/doklad.pdf"])
    }

    @Test func attachmentsOutsideTheFolderDoNotTakeThePlacesOfThoseInIt() async throws {
        // doklad.pdf matches best but only a note outside "Jiny" uses it; scan.png is used by Jiny/Druha.md too.
        try await enricher(["doklad.pdf": "zebra zebra zebra zebra", "scan.png": "zebra"]).run()
        let inFolder = try await index.searchAttachments("zebra", limit: 1, folder: "Jiny")
        #expect(inFolder.map(\.attachment.path) == ["attachments/scan.png"])
        let hybrid = try await index.hybridSearch("zebra", limit: 5, folder: "Jiny")
        #expect(hybrid.map(\.note.path) == ["Jiny/Druha.md"])
    }

    @Test func aRefusedNoteIsNotInTheRanking() async throws {
        try await enricher(["scan.png": "zebra"]).run()
        let hits = try await index.hybridSearch("zebra", allowNote: { $0 != "Faktury.md" })
        #expect(hits.map(\.note.path) == ["Jiny/Druha.md"])
    }

    @Test func eraseForgetsTheText() async throws {
        try await enricher(["scan.png": "delta"]).run()
        try await index.erase()
        #expect(try await index.searchAttachments("delta").isEmpty)
        #expect(try await index.scalar("SELECT count(*) FROM attachment_text") == 0)
    }

    @Test func theTextOfALockedAttachmentLeavesTheFilesOfTheIndex() async throws {
        let word = "tajnaslovokolibrik"
        try await enricher(["scan.png": word]).run()
        try env.remove("attachments/scan.png")
        try await indexer.sync()
        try await index.scrub()
        for name in try FileManager.default.contentsOfDirectory(atPath: env.indexDirectory.path) {
            let data = try Data(contentsOf: env.indexDirectory.appendingPathComponent(name))
            #expect(data.range(of: Data(word.utf8)) == nil, "\(name) still has the text")
        }
    }
}

final class SpyExtractor: AttachmentTextExtractor, @unchecked Sendable {
    private let lock = NSLock()
    private var read: [String] = []
    var names: [String] { lock.withLock { read.sorted() } }

    func extractText(from url: URL, kind: String, control: ExtractionControl) throws -> ExtractedText? {
        lock.withLock { read.append(url.lastPathComponent) }
        return ExtractedText(source: "ocr", text: "")
    }
}

/// Blocks in the read of the first file until it is cancelled.
final class BlockingExtractor: AttachmentTextExtractor, @unchecked Sendable {
    private let lock = NSLock()
    private var flag = false
    var started: Bool { lock.withLock { flag } }

    func extractText(from url: URL, kind: String, control: ExtractionControl) throws -> ExtractedText? {
        lock.withLock { flag = true }
        while !control.isCancelled { Thread.sleep(forTimeInterval: 0.005) }
        throw CancellationError()
    }
}

/// A protected attachment (`photo.png.n62lock`, docs/16) is cipher text: it is not an image or a PDF for the index,
/// so nothing is ever read from it (no OCR) and its plain name is not taken for the file.
@Suite struct ProtectedAttachmentIndexTests {
    @Test func anEncryptedAttachmentIsNeverAnImageOrAPdf() {
        #expect(Keys.attachmentKind("Notes/photo.png.n62lock") == "other")
        #expect(Keys.attachmentKind("Scan.pdf.n62lock") == "other")
        #expect(Keys.attachmentKind("photo.png") == "image")
    }
}
