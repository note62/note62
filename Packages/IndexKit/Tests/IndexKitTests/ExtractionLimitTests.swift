import Foundation
import GRDB
import Testing
import VaultKit

@testable import IndexKit

/// The hard limit of one extraction (#566): it starts with the extraction, a hung extractor does not hold up the
/// next files, and a cancellation or a timeout is not turned into the other.
@Suite struct ExtractionLimitTests {
    @Test(.timeLimit(.minutes(1)))
    func aCancellationBeforeTheContinuationIsRegisteredIsNotLost() async throws {
        let outcome = ExtractionOutcome()
        outcome.finish(throwing: CancellationError())
        await #expect(throws: CancellationError.self) {
            _ = try await Self.register(on: outcome)
        }
    }

    private static func register(on outcome: ExtractionOutcome) async throws -> ExtractedText? {
        try await withCheckedThrowingContinuation { continuation in outcome.begin(continuation) }
    }

    @Test(.timeLimit(.minutes(1)))
    func theTextOfAFileIsNotKeptOnceItWasDelivered() async throws {
        let outcome = ExtractionOutcome()
        async let delivered = Self.register(on: outcome)
        while !outcome.isWaiting { await Task.yield() }
        outcome.finish(returning: ExtractedText(source: "ocr", text: "long text of a PDF"))
        #expect(try await delivered?.text == "long text of a PDF")
        #expect(!outcome.holdsAnswer)
        // An answer that comes before the waiting is kept until it is delivered, and not longer.
        let early = ExtractionOutcome()
        early.finish(returning: ExtractedText(source: "ocr", text: "early"))
        #expect(early.holdsAnswer)
        #expect(try await Self.register(on: early)?.text == "early")
        #expect(!early.holdsAnswer)
    }

    @Test(.timeLimit(.minutes(2)))
    func manyHungExtractorsDoNotKeepTheNextFileFromStartingOrMakeItFail() async throws {
        let env = try TestVault()
        let hung = 80
        var note = "# Prilohy\n\n"
        for number in 0..<hung {
            let name = String(format: "a%03d.png", number)
            note += "![[\(name)]]\n"
            try env.writeData("attachments/\(name)", Data([UInt8(number), 1]))
        }
        note += "![[zz.png]]\n"
        try env.writeData("attachments/zz.png", Data([9, 9]))
        try env.write("Prilohy.md", note)
        let index = try env.openIndex()
        try await VaultIndexer(vault: env.vault, index: index).sync()
        let extractor = HangingExtractor(hangingPrefix: "a", failing: "")
        defer { for _ in 0..<hung { extractor.release() } }
        var configuration = IndexEnricher.Configuration()
        configuration.attachmentTimeout = 0.05
        configuration.attachmentGrace = 0.05
        try await IndexEnricher(
            vault: env.vault, index: index, embedder: nil, extractor: extractor, configuration: configuration
        ).run()
        // The file after the hung ones was started at once and read, not given up as if it had hung too.
        let text = try await index.scalar(
            "SELECT count(*) FROM attachment_text WHERE path_key LIKE '%zz.png' AND text = 'text'")
        #expect(text == 1)
    }

    @Test(.timeLimit(.minutes(3)))
    func anExtractorThatThrowsOnBeingToldToStopDoesNotCancelTheRun() async throws {
        let env = try TestVault()
        try env.write("N.md", "# N\n\n![[a.png]]\n")
        try env.writeData("attachments/a.png", Data([1, 2]))
        let index = try env.openIndex()
        try await VaultIndexer(vault: env.vault, index: index).sync()
        var configuration = IndexEnricher.Configuration()
        configuration.attachmentTimeout = 0.05
        configuration.attachmentGrace = 0.05
        // The run goes on (it is not cancelled by the timeout) and the file is recorded as an error.
        let report = try await IndexEnricher(
            vault: env.vault, index: index, embedder: nil, extractor: SpinningExtractor(), configuration: configuration
        ).run()
        #expect(report.attachmentsRead == 1)
        #expect(try await index.scalar("SELECT count(*) FROM attachment_text WHERE source = 'error'") == 1)
    }
}

/// Waits until it is told to stop and then throws `CancellationError`, as an extractor that looks at its control
/// does. It sleeps between looks (a spinning thread starves the watchdog on a runner with few cores), and gives up
/// by itself after a while so that a failure of the test does not leave a thread running for ever.
struct SpinningExtractor: AttachmentTextExtractor {
    func extractText(from url: URL, kind: String, control: ExtractionControl) throws -> ExtractedText? {
        let giveUp = Date().addingTimeInterval(120)
        while !control.isCancelled && Date() < giveUp { Thread.sleep(forTimeInterval: 0.005) }
        throw CancellationError()
    }
}
