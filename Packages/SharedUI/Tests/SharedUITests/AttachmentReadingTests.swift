import Foundation
import IndexKit
import Testing
import VaultKit

@testable import SharedUI

/// A fake reader that counts what it was asked to do: files read and preparations of its model.
final class CountingExtractor: AttachmentTextExtractor, @unchecked Sendable {
    private let lock = NSLock()
    private var reads = 0
    private var preparations = 0
    let text: String

    init(text: String) { self.text = text }

    var readCount: Int { lock.withLock { reads } }
    var prepareCount: Int { lock.withLock { preparations } }

    func extractText(from url: URL, kind: String, control: ExtractionControl) throws -> ExtractedText? {
        lock.withLock { reads += 1 }
        return ExtractedText(source: "ocr", text: text)
    }

    func prepare() { lock.withLock { preparations += 1 } }
}

/// Settings › Attachments (#907): the switch of the text of attachments, the preparation of the model when a vault
/// opens, and the reading kept out of the status bar.
@MainActor
@Suite struct AttachmentReadingTests {
    /// A session with the fake reader and a preparation of its own (not the one of the process), not started yet.
    private func makeSession(
        _ folder: TempFolder, extractor: CountingExtractor, warmup: AttachmentModelWarmup, reads: Bool
    ) throws -> VaultSession {
        let vault = try Vault.open(at: folder.url)
        let indexFolder = folder.url.deletingLastPathComponent().appendingPathComponent("index-" + UUID().uuidString)
        let session = VaultSession(
            vault: vault, indexLocation: .directory(indexFolder), dayNotifications: NotificationCenter())
        session.enrichmentJob.services = EnrichmentServices(
            makeEmbedder: { nil }, makeExtractor: { extractor }, warmup: warmup)
        session.setReadsAttachments(reads)
        return session
    }

    private func sampleFolder() throws -> TempFolder {
        let folder = try TempFolder()
        try folder.write("Bike.md", "# Bike\n\nReplace the chain. ![[scan.png]]\n")
        try folder.writeBytes("scan.png", [1, 2, 3])
        return folder
    }

    /// Waits until the background work stopped, and the clean-up that switching it off started.
    private func settle(_ session: VaultSession) async {
        #expect(await waitUntil(watching: { _ = session.isEnriching }, until: { !session.isEnriching }))
        await session.enrichmentJob.settle?.value
    }

    @Test(.timeLimit(.minutes(1)))
    func offReadsNothingAndOnFillsTheTextIn() async throws {
        let folder = try sampleFolder()
        let extractor = CountingExtractor(text: "tajnaslovokolibrik")
        let session = try makeSession(folder, extractor: extractor, warmup: AttachmentModelWarmup(), reads: false)
        defer { session.stop() }
        await session.start()
        await session.waitForIndex()
        await settle(session)
        let index = try #require(session.index)
        #expect(extractor.readCount == 0)
        #expect(try await index.searchAttachments("tajnaslovokolibrik").isEmpty)
        #expect(session.attachmentReading == .off)

        session.setReadsAttachments(true)
        #expect(
            await waitUntil(watching: { _ = session.searchRevision }, until: { extractor.readCount > 0 }),
            "switched on, the attachment was not read")
        await settle(session)
        #expect(try await index.searchAttachments("tajnaslovokolibrik").count == 1)
        #expect(
            await waitUntil(
                watching: { _ = session.attachmentReading }, until: { session.attachmentReading == .done }))

        let revision = session.searchRevision
        session.setReadsAttachments(false)
        // An open search looks again at once (it stops using the text of attachments).
        #expect(session.searchRevision > revision)
        await settle(session)
        #expect(try await index.searchAttachments("tajnaslovokolibrik").isEmpty)
        #expect(try await !index.hasEnrichment(vectors: false, attachments: true))
    }

    @Test(.timeLimit(.minutes(1)))
    func theModelIsPreparedOnlyWithTheSwitchOnAndOncePerLaunch() async throws {
        let folder = try sampleFolder()
        let extractor = CountingExtractor(text: "slovo")
        let warmup = AttachmentModelWarmup()
        let off = try makeSession(folder, extractor: extractor, warmup: warmup, reads: false)
        await off.start()
        await off.waitForIndex()
        await settle(off)
        #expect(extractor.prepareCount == 0)
        #expect(warmup.current == .idle)

        off.setReadsAttachments(true)
        #expect(
            await waitUntil(
                watching: { _ = off.enrichmentJob.modelState }, until: { off.enrichmentJob.modelState == .done }))
        await settle(off)
        off.setReadsAttachments(false)
        off.setReadsAttachments(true)
        await settle(off)
        off.stop()

        // Another vault in the same launch: the model is ready, nothing is prepared again.
        let second = try makeSession(folder, extractor: extractor, warmup: warmup, reads: true)
        defer { second.stop() }
        await second.start()
        await second.waitForIndex()
        #expect(
            await waitUntil(
                watching: { _ = second.enrichmentJob.modelState }, until: { second.enrichmentJob.modelState == .done }))
        await settle(second)
        #expect(extractor.prepareCount == 1)
    }

    @Test func theStatusBarShowsTheNotesButNeverTheAttachments() throws {
        let folder = try TempFolder()
        let session = VaultSession(vault: try Vault.open(at: folder.url), dayNotifications: NotificationCenter())
        session.setReadsAttachments(true)
        session.enrichment = .system
        // Notes and attachments left: the bar counts the notes only.
        session.activity.enrichment = EnrichmentProgress(
            remaining: 30, total: 50, attachmentsRemaining: 8, attachmentsTotal: 10)
        #expect(session.searchPreparation == SearchPreparation(done: 18, total: 40))
        // Only attachments left: nothing in the bar, the settings show the count.
        session.activity.enrichment = EnrichmentProgress(
            remaining: 6, total: 50, attachmentsRemaining: 6, attachmentsTotal: 10)
        #expect(session.searchPreparation == nil)
        #expect(session.attachmentReading == .reading(done: 4, total: 10))
        // The model is still being prepared and nothing was read yet.
        session.enrichmentJob.modelState = .running
        session.activity.enrichment = EnrichmentProgress(
            remaining: 10, total: 10, attachmentsRemaining: 10, attachmentsTotal: 10)
        #expect(session.searchPreparation == nil)
        #expect(session.attachmentReading == .preparingModel)
        // Working on attachments without the search by meaning: no "Preparing search…" either.
        session.enrichment = .none
        session.activity.enrichment = nil
        session.isEnriching = true
        #expect(session.searchPreparation == nil)
    }
}
