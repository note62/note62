#if canImport(Vision) && canImport(PDFKit) && canImport(CoreText)
import CoreGraphics
import CoreText
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
import VaultKit

@testable import IndexKit

/// Vision and PDFKit on files made here: a PNG with text, a PDF with a text layer and a PDF that is only a picture
/// of text. Small files, nothing personal in them.
///
/// The first use of Vision on a machine can take about a minute (the system prepares the model), so CI does not run
/// these: they run with `NOTE62_SYSTEM_TESTS=1`, one after another.
@Suite(.serialized, .enabled(if: systemTestsEnabled), .timeLimit(.minutes(3))) struct SystemExtractorTests {
    // MARK: Fixtures

    private static func draw(_ text: String, in context: CGContext, size: CGSize) {
        let font = CTFontCreateWithName("Helvetica-Bold" as CFString, 72, nil)
        let attributes: [NSAttributedString.Key: Any] = [
            .font: font, .foregroundColor: CGColor(gray: 0, alpha: 1),
        ]
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attributes))
        context.textPosition = CGPoint(x: 40, y: size.height / 2 - 24)
        CTLineDraw(line, context)
    }

    /// A white bitmap with black text.
    static func textImage(_ text: String) -> CGImage {
        let size = CGSize(width: 1_400, height: 220)
        let context = CGContext(
            data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)!
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(origin: .zero, size: size))
        draw(text, in: context, size: size)
        return context.makeImage()!
    }

    static func png(_ text: String) -> Data {
        let data = NSMutableData()
        let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, textImage(text), nil)
        CGImageDestinationFinalize(destination)
        return data as Data
    }

    /// A one page PDF: the text as text (`asPicture` false) or the picture of the text (true, no text layer).
    static func pdf(_ text: String, asPicture: Bool) -> Data {
        let data = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: 1_400, height: 220)
        let context = CGContext(consumer: CGDataConsumer(data: data)!, mediaBox: &box, nil)!
        context.beginPDFPage(nil)
        if asPicture {
            context.draw(textImage(text), in: box)
        } else {
            context.setFillColor(gray: 1, alpha: 1)
            context.fill(box)
            draw(text, in: context, size: box.size)
        }
        context.endPDFPage()
        context.closePDF()
        return data as Data
    }

    // MARK: Tests

    private func extract(_ data: Data, name: String, kind: String) throws -> ExtractedText {
        let url = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent(
            "ocr-\(UUID().uuidString)-\(name)")
        try data.write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        return try #require(
            try SystemAttachmentTextExtractor().extractText(from: url, kind: kind, control: ExtractionControl()))
    }

    @Test func recognizesTheTextOfAnImage() throws {
        let found = try extract(Self.png("Bicycle chain replacement"), name: "a.png", kind: "image")
        #expect(found.source == "ocr")
        #expect(found.text.lowercased().contains("bicycle"))
        #expect(found.text.lowercased().contains("replacement"))
    }

    @Test func readsTheTextLayerOfAPDFWithoutRecognition() throws {
        let found = try extract(Self.pdf("Warranty certificate", asPicture: false), name: "a.pdf", kind: "pdf")
        #expect(found.source == "pdf-text")
        #expect(found.text.lowercased().contains("warranty"))
    }

    @Test func recognizesAPDFThatIsOnlyAPicture() throws {
        let found = try extract(Self.pdf("Scanned receipt", asPicture: true), name: "b.pdf", kind: "pdf")
        #expect(found.source == "pdf-ocr")
        #expect(found.text.lowercased().contains("receipt"))
    }

    @Test func anImageOverThePixelLimitIsNotRead() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).png")
        defer { try? FileManager.default.removeItem(at: url) }
        try Self.png("Faktura 4711").write(to: url)
        var extractor = SystemAttachmentTextExtractor()
        extractor.maxImagePixels = 1_000
        #expect(try extractor.extractText(from: url, kind: "image", control: ExtractionControl()) == nil)
    }

    @Test func aCancelledExtractionThrows() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).pdf")
        defer { try? FileManager.default.removeItem(at: url) }
        try Self.pdf("Faktura 4711", asPicture: true).write(to: url)
        let control = ExtractionControl()
        control.cancel()
        #expect(throws: CancellationError.self) {
            try SystemAttachmentTextExtractor().extractText(from: url, kind: "pdf", control: control)
        }
    }

    @Test func aFileThatIsNotAnImageGivesNothing() throws {
        let url = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("ocr-\(UUID().uuidString).png")
        try Data("not an image".utf8).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        #expect(
            try SystemAttachmentTextExtractor().extractText(from: url, kind: "image", control: ExtractionControl())
                == nil)
    }

    @Test func theIndexFindsTheTextOfImagesAndPDFsAndTheNoteThatEmbedsThem() async throws {
        let env = try TestVault()
        try env.write(
            "Doklady.md", "# Doklady\n\n![[retez.png]]\n\n![[zaruka.pdf]]\n\n![[uctenka.pdf]]\n")
        try env.writeData("attachments/retez.png", Self.png("Bicycle chain replacement"))
        try env.writeData("attachments/zaruka.pdf", Self.pdf("Warranty certificate", asPicture: false))
        try env.writeData("attachments/uctenka.pdf", Self.pdf("Scanned receipt", asPicture: true))
        let index = try env.openIndex()
        try await VaultIndexer(vault: env.vault, index: index).sync()
        let enricher = IndexEnricher(
            vault: env.vault, index: index, embedder: nil, extractor: SystemAttachmentTextExtractor())
        #expect(try await enricher.run().attachmentsRead == 3)
        for (word, file) in [("replacement", "retez.png"), ("warranty", "zaruka.pdf"), ("receipt", "uctenka.pdf")] {
            let hits = try await index.hybridSearch(word, mode: .exact)
            #expect(hits.map(\.note.path) == ["Doklady.md"], "\(word)")
            #expect(hits.first?.attachment == "attachments/\(file)", "\(word)")
            #expect(hits.first?.snippet.highlights.isEmpty == false, "\(word)")
        }
    }
}
#endif

#if canImport(NaturalLanguage)
import Foundation
import Testing
import VaultKit

@testable import IndexKit

private let systemEmbedder = SystemTextEmbedder()

/// The model of the system, when it is on the machine (a runner without the assets skips these).
@Suite(.serialized, .enabled(if: systemTestsEnabled && systemEmbedder != nil), .timeLimit(.minutes(5)))
struct SystemEmbedderTests {
    @Test func vectorsHaveUnitLengthAndTheModelIDIsStable() throws {
        let embedder = try #require(systemEmbedder)
        let vector = try embedder.embed("Servis kola: výměna řetězu")
        #expect(vector.count == embedder.dimension)
        #expect(abs(vector.reduce(0) { $0 + $1 * $1 } - 1) < 0.001)
        #expect(embedder.modelID.hasPrefix("apple.nl-contextual.latin."))
        #expect(SystemTextEmbedder()?.modelID == embedder.modelID)
        #expect(throws: EmbeddingError.self) { try embedder.embed("   ") }
    }

    @Test func relatedCzechTextIsCloserThanUnrelatedText() throws {
        let embedder = try #require(systemEmbedder)
        func similarity(_ a: String, _ b: String) throws -> Float {
            zip(try embedder.embed(a), try embedder.embed(b)).reduce(0) { $0 + $1.0 * $1.1 }
        }
        let query = "co jsem psal o opravě kola"
        let related = try similarity(query, "Servis kola: výměna řetězu a přehazovačky, promazání a seřízení brzd.")
        let unrelated = try similarity(query, "Recept na svíčkovou s knedlíkem a šlehačkou.")
        #expect(related > unrelated)
    }

    @Test func searchesTheSampleVaultWithTheSystemModel() async throws {
        let embedder = try #require(systemEmbedder)
        let env = try TestVault(copying: TestVault.sampleVault)
        let index = try env.openIndex()
        try await VaultIndexer(vault: env.vault, index: index).sync()
        let report = try await IndexEnricher(vault: env.vault, index: index, embedder: embedder, extractor: nil).run()
        #expect(report.embeddedChunks > 20 && report.failedChunks == 0)
        // No note says "bicykl": the full text finds nothing, the meaning finds the notes about the bike.
        let hits = try await index.hybridSearch("oprava bicyklu", embedder: embedder, limit: 5)
        #expect(!hits.isEmpty)
        #expect(hits.prefix(5).contains { $0.note.path.hasPrefix("Projects/Kolo/") })
    }
}
#endif
