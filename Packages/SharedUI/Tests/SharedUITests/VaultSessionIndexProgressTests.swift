import Foundation
import IndexKit
import Testing
import VaultKit

@testable import SharedUI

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

    /// Samples `indexProgress` until `done` says stop; returns what was seen.
    private func watch(_ session: VaultSession, until done: () -> Bool) async -> [IndexProgress] {
        var seen: [IndexProgress] = []
        while !done() {
            if let progress = session.indexProgress, seen.last != progress { seen.append(progress) }
            try? await Task.sleep(for: .milliseconds(1))
        }
        return seen
    }

    @Test func theFirstRunShowsProgressAndTheFilesItCouldNotRead() async throws {
        let folder = try TempFolder()
        try await folder.writeMany(700, path: { "Notes/Note \($0).md" }, text: "# Note\n- [ ] task\n")
        try folder.writeBytes("Notes/Broken.md", [0xFF, 0xFE, 0x00, 0xC3, 0x28])
        let session = try session(folder)
        defer { session.stop() }
        let starting = Task { await session.start() }
        let seen = await watch(session) { session.indexState == .ready }
        await starting.value
        await session.waitForIndex()
        #expect(seen.contains { $0.phase == .writing && $0.total == 701 })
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
        let starting = Task { await session.start() }
        var revisions = Set<Int>()
        _ = await watch(session) {
            revisions.insert(session.indexRevision)
            return session.indexState == .ready
        }
        await starting.value
        await session.waitForIndex()
        // The revision grew while the run was going on, not only once at its end.
        #expect(revisions.count > 2)
    }

    @Test func aBatchOfChangesFromTheWatcherIsWorkInProgress() async throws {
        let folder = try TempFolder()
        try folder.write("First.md", "# First\n")
        let session = try session(folder)
        defer { session.stop() }
        await session.start()
        await session.waitForIndex()
        #expect(session.indexState == .ready)
        #expect(session.indexProgress == nil)
        // A big folder is copied into the vault; the state stays `.ready`, yet the bar must show the work.
        try await folder.writeMany(900, path: { "Copied/Note \($0).md" }, text: "# Copied\n- [ ] task\n")
        await session.handle([.rescan])
        let index = try #require(session.index)
        var seen: [IndexProgress] = []
        var sawWorking = false
        let deadline = Date().addingTimeInterval(30)
        while Date() < deadline {
            if let progress = session.indexProgress {
                if seen.last != progress { seen.append(progress) }
                if session.isIndexing, session.indexState == .ready { sawWorking = true }
            }
            if (try? await index.stats().notes) == 901, session.indexProgress == nil { break }
            try? await Task.sleep(for: .milliseconds(1))
        }
        #expect(sawWorking)
        #expect(seen.contains { $0.phase == .writing && $0.total == 900 })
        #expect(session.indexProgress == nil)
        #expect(try await index.stats().notes == 901)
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
