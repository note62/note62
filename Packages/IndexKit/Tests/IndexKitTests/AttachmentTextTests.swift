import Foundation
import GRDB
import Testing
import VaultKit

@testable import IndexKit

/// The text of attachments (docs/17, "OCR obrázků a PDF"): what is stored and found does not depend on Vision, so
/// it is tested with a fake extractor; the real one is tested below where Vision and PDFKit exist.
struct FakeExtractor: AttachmentTextExtractor {
    var texts: [String: String]

    func extractText(from url: URL, kind: String) throws -> ExtractedText? {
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

    func extractText(from url: URL, kind: String) throws -> ExtractedText? {
        lock.withLock { read.append(url.lastPathComponent) }
        return ExtractedText(source: "ocr", text: "")
    }
}
