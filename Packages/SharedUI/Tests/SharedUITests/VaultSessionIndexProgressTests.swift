import Foundation
import IndexKit
import Testing
import VaultKit

@testable import SharedUI

/// Holds the indexer at the first progress value that matches, until the test lets it go (the way the indexer is
/// stopped at a point where the test can look at the status bar, however slow the machine is). Gives up after
/// 120 seconds so a failing test never hangs.
private final class ProgressGate: @unchecked Sendable {
    private let lock = NSLock()
    private let semaphore = DispatchSemaphore(value: 0)
    private let matches: @Sendable (IndexProgress) -> Bool
    private var held = false

    init(matches: @escaping @Sendable (IndexProgress) -> Bool) { self.matches = matches }

    var hasHeld: Bool { lock.withLock { held } }

    /// Called from the indexer's tasks for every value it reports.
    func receive(_ progress: IndexProgress?) {
        guard let progress, matches(progress) else { return }
        let first = lock.withLock {
            defer { held = true }
            return !held
        }
        if first { _ = semaphore.wait(timeout: .now() + 120) }
    }

    func release() { semaphore.signal() }
}

/// What the status bar shows of the index work (issue #534): progress of the first run and of the runs for changes
/// on the disk, failures and the files that could not be indexed.
@MainActor
@Suite struct VaultSessionIndexProgressTests {
    private func session(_ folder: TempFolder) throws -> VaultSession {
        let vault = try Vault.open(at: folder.url)
        let indexFolder = folder.url.deletingLastPathComponent().appendingPathComponent("index-" + UUID().uuidString)
        let session = VaultSession(
            vault: vault, watcherBackend: .polling(interval: 60), indexLocation: .directory(indexFolder),
            dayNotifications: NotificationCenter())
        session.setIndexProgressInterval(.milliseconds(1), refresh: 0)
        return session
    }

    /// Waits until `condition` holds (120 seconds at most) instead of sampling a state that may be gone already.
    private func waitUntil(_ condition: () -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(120)
        while !condition(), Date() < deadline { try? await Task.sleep(for: .milliseconds(1)) }
        return condition()
    }

    @Test func theFirstRunShowsProgressAndTheFilesItCouldNotRead() async throws {
        let folder = try TempFolder()
        try await folder.writeMany(700, path: { "Notes/Note \($0).md" }, text: "# Note\n- [ ] task\n")
        try folder.writeBytes("Notes/Broken.md", [0xFF, 0xFE, 0x00, 0xC3, 0x28])
        let session = try session(folder)
        defer { session.stop() }
        // The indexer waits at the progress of the writing until the test has seen it in the status bar.
        let gate = ProgressGate { $0.phase == .writing && $0.total == 701 }
        session.activity.progressTap = gate.receive
        let starting = Task { await session.start() }
        #expect(await waitUntil { gate.hasHeld })
        #expect(await waitUntil { session.indexProgress?.phase == .writing && session.indexProgress?.total == 701 })
        #expect(session.isIndexing)
        gate.release()
        await starting.value
        await session.waitForIndex()
        #expect(session.indexProgress == nil)
        #expect(!session.isIndexing)
        #expect(session.indexProblems.map(\.path) == ["Notes/Broken.md"])
        #expect(try await #require(session.index).stats().notes == 700)
    }

    @Test func tasksAreRefreshedWhileTheFirstRunGoes() async throws {
        let folder = try TempFolder()
        try await folder.writeMany(700, path: { "Notes/Note \($0).md" }, text: "# Note\n- [ ] task\n")
        let session = try session(folder)
        defer { session.stop() }
        // The indexer waits after the first notes were written until the lists have been refreshed.
        let gate = ProgressGate { $0.phase == .writing && $0.processed > 0 }
        session.activity.progressTap = gate.receive
        let before = session.indexRevision
        let starting = Task { await session.start() }
        #expect(await waitUntil { gate.hasHeld })
        // The revision grew while the run was going on, not only once at its end.
        #expect(await waitUntil { session.indexRevision > before })
        #expect(session.indexState == .building)
        gate.release()
        await starting.value
        await session.waitForIndex()
    }

    @Test func aBatchOfChangesFromTheWatcherIsWorkInProgress() async throws {
        let folder = try TempFolder()
        try folder.write("First.md", "# First\n")
        // The first run has one note, so only the run for the copied folder (900 notes) is held.
        let gate = ProgressGate { $0.phase == .writing && $0.total == 900 }
        let session = try session(folder)
        defer { session.stop() }
        session.activity.progressTap = gate.receive
        await session.start()
        await session.waitForIndex()
        #expect(session.indexState == .ready)
        #expect(session.indexProgress == nil)
        // A big folder is copied into the vault; the state stays `.ready`, yet the bar must show the work.
        try await folder.writeMany(900, path: { "Copied/Note \($0).md" }, text: "# Copied\n- [ ] task\n")
        await session.handle([.rescan])
        let index = try #require(session.index)
        #expect(await waitUntil { gate.hasHeld })
        #expect(await waitUntil { session.indexProgress?.phase == .writing && session.indexProgress?.total == 900 })
        #expect(session.isIndexing)
        #expect(session.indexState == .ready)
        gate.release()
        var notes = 0
        let deadline = Date().addingTimeInterval(120)
        while Date() < deadline {
            notes = (try? await index.stats().notes) ?? 0
            if notes == 901, session.indexProgress == nil { break }
            try? await Task.sleep(for: .milliseconds(1))
        }
        #expect(session.indexProgress == nil)
        #expect(notes == 901)
    }

    @Test func aLateValueNeverReplacesANewerOne() async throws {
        let folder = try TempFolder()
        let session = try session(folder)
        defer { session.stop() }
        session.applyIndexProgress(IndexProgress(phase: .writing, processed: 5, total: 10), number: 5)
        session.applyIndexProgress(IndexProgress(phase: .writing, processed: 2, total: 10), number: 2)
        #expect(session.indexProgress?.processed == 5)
        session.applyIndexProgress(nil, number: 6)
        #expect(session.indexProgress == nil)
        #expect(!session.isIndexing)
    }

    @Test func aNewConsumerStartsItsNumberingAndDropsTheOldProgress() async throws {
        let folder = try TempFolder()
        let session = try session(folder)
        defer { session.stop() }
        // The run before the recovery sent many values and was cut off in the middle.
        _ = session.startProgressConsumer()
        session.applyIndexProgress(IndexProgress(phase: .writing, processed: 5, total: 10), number: 50)
        #expect(session.isIndexing)
        // The recovery starts a new sink whose numbers begin at one again.
        let sink = session.startProgressConsumer()
        #expect(session.indexProgress == nil)
        session.applyIndexProgress(IndexProgress(phase: .writing, processed: 1, total: 3), number: sink.send(nil))
        session.finishIndexProgress()
        #expect(session.indexProgress == nil)
        #expect(!session.isIndexing)
    }

    @Test func theListsAreRefreshedAtMostOnceInTheRefreshInterval() async throws {
        let folder = try TempFolder()
        let session = try session(folder)
        defer { session.stop() }
        session.setIndexProgressInterval(.milliseconds(1), refresh: 3600)
        let before = session.indexRevision
        for number in 1...5 {
            session.applyIndexProgress(IndexProgress(phase: .writing, processed: number, total: 10), number: number)
        }
        #expect(session.indexRevision == before + 1)
    }

    @Test func aFailedRunIsShownAndClearedByTheNextOne() async throws {
        let folder = try TempFolder()
        try folder.write("A.md", "# A\n")
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        let index = try #require(session.index)
        session.indexRunDone(.failure(IndexError.database("SQLITE_BUSY")), index: index)
        #expect(session.indexRunFailure == "The search index could not be read or written.")
        #expect(session.indexRunFailure?.contains("IndexKit") == false)
        session.indexRunDone(.success(IndexReport()), index: index)
        #expect(session.indexRunFailure == nil)
    }

    @Test func aFailureOfTheIndexIsReadable() {
        let text = VaultSession.indexFailureText(IndexError.corrupted("malformed disk image"))
        #expect(text == "The search index is damaged and has to be rebuilt.")
        #expect(VaultSession.indexFailureText(CocoaError(.fileReadNoSuchFile)).isEmpty == false)
    }
}

@MainActor
@Suite struct VaultSessionIndexProgressFixTests {
    @Test func switchingEnrichmentOffClearsItsProgress() async throws {
        let folder = try TempFolder()
        try folder.write("A.md", "# A\n")
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        session.enrichment = .system
        session.activity.enrichment = EnrichmentProgress(remaining: 5, total: 10)
        session.setEnrichment(.none)
        #expect(session.enrichmentProgress == nil)
    }

    @Test func theProgressTellsWhenOnlyAttachmentsAreLeft() async throws {
        let folder = try TempFolder()
        try folder.write("Bike.md", "# Bike\n\nReplace the chain. ![[scan.png]] ![[plan.pdf]]\n")
        try folder.writeBytes("scan.png", [1, 2, 3])
        try folder.writeBytes("plan.pdf", [4, 5, 6])
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        let index = try #require(session.index)
        session.enrichment = .system
        session.enrichmentJob.backlogParts = (chunks: true, attachments: true)
        await session.updateEnrichmentProgress(index: index, reset: true)
        let notes = try #require(session.enrichmentProgress)
        #expect(!notes.isReadingAttachments)  // the notes are not done yet
        #expect(notes.attachmentsRemaining == 2 && notes.attachmentsTotal == 2)
        // The vectors are done, the attachments not: the status bar says what takes the time.
        try await IndexEnricher(vault: session.vault, index: index, embedder: SearchTopicEmbedder(), extractor: nil)
            .run()
        await session.updateEnrichmentProgress(index: index)
        let attachments = try #require(session.enrichmentProgress)
        #expect(attachments.isReadingAttachments)
        #expect(attachments.attachmentsDone == 0 && attachments.attachmentsTotal == 2)
        try await IndexEnricher(
            vault: session.vault, index: index, embedder: nil, extractor: SearchTextExtractor(text: "slovo")
        ).run()
        await session.updateEnrichmentProgress(index: index)
        #expect(session.enrichmentProgress == nil)
    }

    @Test func aDeletedProblemFileLeavesTheListAfterARunThatChangedNoCounter() async throws {
        let folder = try TempFolder()
        try folder.write("A.md", "# A\n")
        try folder.writeBytes("Broken.md", [0xFF, 0xFE, 0x00, 0xC3, 0x28])
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        #expect(session.indexProblems.map(\.path) == ["Broken.md"])
        try FileManager.default.removeItem(at: folder.url.appendingPathComponent("Broken.md"))
        let index = try #require(session.index)
        _ = try await VaultIndexer(vault: session.vault, index: index).sync()
        session.indexRunDone(.success(IndexReport()), index: index)  // nothing changed in the counters
        var cleared = false
        for _ in 0..<200 where !cleared {
            cleared = session.indexProblems.isEmpty
            if !cleared { try await Task.sleep(for: .milliseconds(10)) }
        }
        #expect(cleared)
    }
}
