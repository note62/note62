import Foundation
import IndexKit
import VaultKit

/// The background work as the application runs it (#870, #892): one enricher with the model and the reader of the
/// system. Measures when the notes are done (vectors), when the attachments are, what reading took by kind of
/// file, and the full text search meanwhile. Stops at the time limit.
func benchmarkEnrichment(vault: Vault, index: VaultIndex, seconds: Double) async throws {
    let embedder = SystemServices.makeEmbedder()
    let extractor = SystemServices.makeAttachmentExtractor().map(TimingExtractor.init)
    guard embedder != nil || extractor != nil else {
        print("neither the model nor the reader of the system is available on this machine")
        return
    }
    let backlog = try await index.enrichmentBacklog()
    print("to do: \(backlog.chunks) chunks, \(backlog.attachments) attachments")
    let enricher = IndexEnricher(vault: vault, index: index, embedder: embedder, extractor: extractor)
    let started = clock.now
    let task = Task { try await enricher.run() }
    let deadline = started + .seconds(seconds)
    var notesDone: Duration?
    var slowestDuringNotes = Duration.zero
    var slowestDuringAttachments = Duration.zero
    var left = backlog
    while clock.now < deadline, !left.isEmpty {
        try? await Task.sleep(for: .milliseconds(200))
        let searched = clock.now
        _ = try await index.search("servis kola", limit: 50)
        let took = searched.duration(to: clock.now)
        left = try await index.enrichmentBacklog(chunks: embedder != nil, attachments: extractor != nil)
        if notesDone == nil {
            slowestDuringNotes = max(slowestDuringNotes, took)
            if left.chunks == 0 { notesDone = started.duration(to: clock.now) }
        } else {
            slowestDuringAttachments = max(slowestDuringAttachments, took)
        }
    }
    let total = started.duration(to: clock.now)
    task.cancel()
    _ = try? await task.value
    let status = try await index.embeddingStatus()
    if let model = embedder {
        let done = notesDone.map { String(format: "%.1f s", $0.seconds) } ?? "not done"
        print("notes (\(model.modelID)): \(status.embedded) of \(status.chunks) chunks, done after \(done)")
    }
    print(
        String(
            format: "everything %@ after %.1f s (%d chunks and %d attachments left)",
            left.isEmpty ? "done" : "NOT done", total.seconds, left.chunks, left.attachments))
    if let notesDone, left.attachments == 0 {
        print(String(format: "attachments done %.1f s after the notes", (total - notesDone).seconds))
    }
    print("full text search: at most \(slowestDuringNotes.ms) while the notes, \(slowestDuringAttachments.ms) after")
    extractor?.printSummary()
}

extension Duration {
    var seconds: Double { Double(components.seconds) + Double(components.attoseconds) / 1e18 }
    var ms: String { formatted(.units(allowed: [.milliseconds])) }
}

/// The reader of the system, timed: how long the models took to load and the files by the source of their text
/// (`ocr`, `pdf-text`, `pdf-ocr`, `none`).
final class TimingExtractor: AttachmentTextExtractor, @unchecked Sendable {
    private let base: any AttachmentTextExtractor
    private let lock = NSLock()
    private var prepared: Double?
    private struct Files { var count = 0, seconds = 0.0, slowest = 0.0 }
    private var files: [String: Files] = [:]

    init(_ base: any AttachmentTextExtractor) { self.base = base }

    func prepare() {
        let started = Date()
        base.prepare()
        lock.withLock { prepared = Date().timeIntervalSince(started) }
    }

    func extractText(from url: URL, kind: String, control: ExtractionControl) throws -> ExtractedText? {
        let started = Date()
        let found = try base.extractText(from: url, kind: kind, control: control)
        let took = Date().timeIntervalSince(started)
        lock.withLock {
            let key = found?.source ?? "none"
            let old = files[key] ?? Files()
            files[key] = Files(count: old.count + 1, seconds: old.seconds + took, slowest: max(old.slowest, took))
        }
        return found
    }

    func printSummary() {
        lock.withLock {
            print(prepared.map { String(format: "models of the reader loaded in %.2f s", $0) } ?? "models not loaded")
            for (source, value) in files.sorted(by: { $0.key < $1.key }) {
                print(
                    String(
                        format: "  %-9@ %4d files, %.1f s together, slowest %.2f s", source as NSString, value.count,
                        value.seconds, value.slowest))
            }
        }
    }
}
