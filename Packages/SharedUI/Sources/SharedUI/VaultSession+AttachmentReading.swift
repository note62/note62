import Foundation
import IndexKit

// The text of attachments (Settings › Attachments, #907): a switch of its own, apart from the search by meaning, the
// preparation of the model of the system when a vault opens, and the state of the reading for the settings. The
// reading is not in the status bar: the notes are searchable without it, and the first file after a clean install
// waits minutes while macOS prepares the model.

/// What the settings show of the reading of attachments.
public enum AttachmentReadingStatus: Sendable, Equatable {
    /// The switch is off.
    case off
    /// macOS prepares the model that reads the text (minutes after a clean install or an update of the system).
    case preparingModel
    /// Attachments read during this run, of the ones there were to read.
    case reading(done: Int, total: Int)
    case done
}

/// What the status bar shows of the background work: the notes prepared for the search by meaning.
public struct SearchPreparation: Sendable, Equatable {
    public var done: Int
    /// 0 while the count is not known.
    public var total: Int
}

/// Where the background work gets its models (the system ones; tests give fakes).
struct EnrichmentServices: Sendable {
    var makeEmbedder: @Sendable () -> (any TextEmbedder)? = { SystemServices.makeEmbedder() }
    var makeExtractor: @Sendable () -> (any AttachmentTextExtractor)? = { SystemServices.makeAttachmentExtractor() }
    /// Prepares the model of the extractor once per launch.
    var warmup = AttachmentModelWarmup.shared
}

extension EnrichmentProgress {
    /// The chunks of notes still without a vector.
    public var notesRemaining: Int { max(0, remaining - attachmentsRemaining) }
    /// The most chunks there were during this run.
    public var notesTotal: Int { max(total - attachmentsTotal, notesRemaining) }
}

extension VaultSession {
    /// Whether the text of images and PDFs is read for the search (Settings › Attachments).
    public internal(set) var readsAttachments: Bool {
        get { enrichmentJob.readsAttachments }
        set { enrichmentJob.readsAttachments = newValue }
    }

    /// Switches the reading of attachments on or off while the vault is open. Off stops it, removes the text of
    /// attachments from the index (also from its files) and does not prepare the model; on reads what is missing.
    public func setReadsAttachments(_ new: Bool) {
        guard new != readsAttachments, !isStopped else { return }
        readsAttachments = new
        restartEnrichment()
    }

    /// Starts the background work again after a switch changed: the job that runs stops, what was switched off is
    /// removed after it, and a new job does what is on.
    func restartEnrichment() {
        let job = enrichmentJob
        let running = job.task
        running?.cancel()
        job.task = nil
        job.isRunning = false
        job.enricher = nil
        if enrichment != .system { embedder = nil }
        isEnriching = false
        activity.enrichment = nil  // the status bar must not keep showing work that was switched off
        // An open search looks again at once: what was switched off is not used any more, even before it is removed.
        job.searchRevision += 1
        if index != nil { removeEnrichment(after: running) }
        scheduleEnrichment()
        startModelWarmup()
    }

    /// Removes what the background work made and is switched off now, after the job that may still be writing ended.
    /// `onlyIfLeft` is for a vault that was opened with a part off: its index may still hold what an earlier run made.
    func removeEnrichment(after running: Task<Void, Never>? = nil, onlyIfLeft: Bool = false) {
        guard let index else { return }
        let job = enrichmentJob
        let previous = job.settle
        job.settle = Task { [weak self] in
            await previous?.value
            await running?.value
            // Read now: what was switched on again meanwhile is made again by the new job, nothing is removed under it.
            guard let self else { return }
            let vectors = self.enrichment == IndexEnrichment.none
            let attachments = !self.readsAttachments
            guard vectors || attachments else { return }
            if onlyIfLeft, (try? await index.hasEnrichment(vectors: vectors, attachments: attachments)) != true {
                return
            }
            try? await index.clearEnrichment(vectors: vectors, attachments: attachments)
            try? await index.scrub()
        }
    }

    public var attachmentReading: AttachmentReadingStatus {
        guard readsAttachments else { return .off }
        let preparing = enrichmentJob.modelState == .running
        if let progress = enrichmentProgress, progress.attachmentsRemaining > 0 {
            if preparing && progress.attachmentsDone == 0 { return .preparingModel }
            return .reading(done: progress.attachmentsDone, total: progress.attachmentsTotal)
        }
        return preparing ? .preparingModel : .done
    }

    /// What the reading of attachments found, for Settings › Attachments; `nil` while the index is not open.
    public func attachmentStatistics() async -> VaultIndex.AttachmentStatistics? {
        guard let index else { return nil }
        return try? await index.attachmentStatistics()
    }

    /// The background work as the status bar shows it: only the notes, never the attachments.
    public var searchPreparation: SearchPreparation? {
        if let progress = enrichmentProgress {
            guard progress.notesRemaining > 0 else { return nil }
            return SearchPreparation(done: progress.notesTotal - progress.notesRemaining, total: progress.notesTotal)
        }
        return isEnriching && enrichment == .system ? SearchPreparation(done: 0, total: 0) : nil
    }

    /// Once the index is open, with the reading on: one small recognition on a thread of a low priority, so that
    /// macOS prepares its model before the first attachment needs it. Once per launch (``EnrichmentServices/warmup``);
    /// it does not hold up the opening or the indexing of the notes.
    func startModelWarmup() {
        guard readsAttachments, !isStopped, index != nil else { return }
        let job = enrichmentJob
        let services = job.services
        guard job.modelState != .done else { return }
        if services.warmup.current != .done { job.modelState = .running }
        DispatchQueue.global(qos: .utility).async {
            guard let extractor = services.makeExtractor() else {
                Task { @MainActor in job.modelState = .idle }
                return
            }
            services.warmup.start(extractor, qos: .utility) {
                Task { @MainActor in job.modelState = .done }
            }
        }
    }
}

extension VaultSession {
    /// A download that keeps size and time changes nothing in the index, but an attachment may have waited for it
    /// (#1131).
    func readWaitingAttachments(index: VaultIndex) {
        guard readsAttachments else { return }
        Task { [weak self] in
            let waiting = try? await index.enrichmentBacklog(chunks: false).attachments
            if let waiting, waiting > 0 { self?.scheduleEnrichment() }
        }
    }
}
