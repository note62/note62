import Foundation
import Testing
import VaultKit

@testable import IndexKit

/// A generated vault of thousands of notes and attachments: the first synchronization has to finish in reasonable
/// time and report its progress (issue #534).
@Suite struct LargeVaultTests {
    static let noteCount = 3000
    static let attachmentCount = 1500

    /// Writes `notes` notes in folders of 100, each with a heading, tags, tasks, links to other notes and to an
    /// attachment, plus `attachments` small files.
    static func generate(_ env: TestVault, notes: Int, attachments: Int) throws {
        for number in 0..<notes {
            let folder = "Folder \(number / 100)"
            let link = (number * 7 + 1) % notes
            let text = """
                ---
                tags: [bulk, group\(number % 20)]
                ---
                # Note \(number)

                Some text about topic\(number % 50) with a link to [[Note \(link)]] and a file ![[file\(number % max(1, attachments)).png]].

                - [ ] Task \(number) a #bulk
                - [x] Done \(number)

                \(String(repeating: "Lorem ipsum dolor sit amet, consectetur adipiscing elit. ", count: 20))
                """
            try env.write("\(folder)/Note \(number).md", text)
        }
        for number in 0..<attachments {
            try env.writeData("Files/file\(number).png", Data(repeating: UInt8(number % 255), count: 64))
        }
    }

    @Test func firstSyncOfALargeVault() async throws {
        let env = try TestVault()
        try Self.generate(env, notes: Self.noteCount, attachments: Self.attachmentCount)
        let index = try env.openIndex()
        let indexer = VaultIndexer(vault: env.vault, index: index)
        let clock = ContinuousClock()
        let started = clock.now
        let seen = ProgressLog()
        let report = try await indexer.sync { seen.add($0) }
        let elapsed = clock.now - started
        print("LARGE-VAULT first sync of \(Self.noteCount) notes, \(Self.attachmentCount) attachments: \(elapsed)")
        #expect(report.added == Self.noteCount)
        let events = seen.events
        #expect(events.first?.phase == .scanning)
        #expect(events.last == IndexProgress(phase: .writing, processed: Self.noteCount, total: Self.noteCount))
        #expect(events.map(\.processed) == events.map(\.processed).sorted())
        #expect(try await index.stats().notes == Self.noteCount)
        #expect(try await index.noteCount() == Self.noteCount)

        let again = clock.now
        let second = try await indexer.sync()
        print("LARGE-VAULT second sync (nothing changed): \(clock.now - again)")
        #expect(!second.changedAnything)
    }

    @Test func followingManyEventsOnALargeVault() async throws {
        let env = try TestVault()
        try Self.generate(env, notes: Self.noteCount, attachments: Self.attachmentCount)
        let index = try env.openIndex()
        let indexer = VaultIndexer(vault: env.vault, index: index)
        try await indexer.sync()
        let copied = 500
        for number in 0..<copied { try env.write("Copied/New \(number).md", "# New \(number)\n- [ ] task \(number)\n") }
        let (stream, continuation) = AsyncStream<[VaultChange]>.makeStream()
        let follower = Task { await indexer.follow(stream) }
        let clock = ContinuousClock()
        let started = clock.now
        // A copy of a folder arrives as many small batches of events.
        for number in 0..<copied {
            continuation.yield([.changed("Copied/New \(number).md")])
            // The watcher reports a folder it cannot describe in detail (too many events at once) as a rescan.
            if number % 10 == 0 { continuation.yield([.rescan]) }
        }
        continuation.finish()
        await follower.value
        print("LARGE-VAULT follow of \(copied) events (and rescans) on \(Self.noteCount) notes: \(clock.now - started)")
        #expect(try await index.stats().notes == Self.noteCount + copied)
    }

    @Test func progressIsReportedAndABadFileDoesNotStopTheRun() async throws {
        let env = try TestVault()
        try Self.generate(env, notes: 450, attachments: 3)
        try env.writeData("Folder 0/Broken.md", Data([0xFF, 0xFE, 0xFD, 0x00, 0xC3, 0x28]))
        let index = try env.openIndex()
        let seen = ProgressLog()
        let report = try await VaultIndexer(vault: env.vault, index: index).sync { seen.add($0) }
        #expect(report.added == 450)
        #expect(report.problems == 1)
        #expect(try await index.stats().notes == 450)
        let issues = try await index.issues()
        #expect(issues.map(\.path) == ["Folder 0/Broken.md"])
        let writing = seen.events.filter { $0.phase == .writing }
        #expect(writing.count >= 3)  // 451 files in batches of 200, plus the start
        #expect(writing.last?.processed == 451)
        #expect(writing.last?.total == 451)
        #expect(writing.last?.problems == 1)
    }

    @Test func aNoteTheDatabaseRefusesIsAProblemAndTheBatchGoesOn() async throws {
        let env = try TestVault()
        let index = try env.openIndex()
        func write(_ name: String, uid: String?) -> (NoteWrite, VaultIndexer.DiskItem) {
            let path = "\(name).md"
            let parsed = NoteParser.parse(text: "# \(name)\n", path: path, mtime: 1, size: 5, hash: name)
            return (
                NoteWrite(kind: .parsed(parsed), forceUID: uid, hints: [:]),
                VaultIndexer.DiskItem(path: path, isNote: true, size: 5, mtime: 1)
            )
        }
        try await index.write { db in
            try db.execute(
                sql: """
                    CREATE TRIGGER refuse_b BEFORE INSERT ON notes WHEN new.path = 'B.md'
                    BEGIN SELECT RAISE(ABORT, 'refused'); END
                    """)
        }
        let batch = [write("A", uid: nil), write("B", uid: nil), write("C", uid: nil)]
        let state = try await index.write { db -> WriteState in
            var state = WriteState()
            for (note, item) in batch {
                try VaultIndexer.applyIsolated(note, item: item, db: db, now: 10, state: &state)
            }
            return state
        }
        #expect(state.report.added == 2)
        #expect(state.report.problems == 1)
        #expect(try await index.stats().notes == 2)
        #expect(try await index.issues().map(\.path) == ["B.md"])
    }

    @Test func changesThatArriveTogetherAreAppliedByOneRun() async throws {
        let env = try TestVault()
        let index = try env.openIndex()
        let indexer = VaultIndexer(vault: env.vault, index: index)
        try await indexer.sync()
        for number in 0..<300 { try env.write("New \(number).md", "# New \(number)\n- [ ] task \(number)\n") }
        let (stream, continuation) = AsyncStream<[VaultChange]>.makeStream()
        let seen = ProgressLog()
        let reports = ReportLog()
        let follower = Task {
            await indexer.follow(
                stream, onReport: { reports.add($0) }, onProgress: { if let progress = $0 { seen.add(progress) } })
        }
        // Many small events, as a copy of a folder produces them.
        for number in 0..<300 { continuation.yield([.changed("New \(number).md")]) }
        continuation.finish()
        await follower.value
        #expect(try await index.stats().notes == 300)
        #expect(reports.added == 300)
        // The run that was in progress and one that took everything that came meanwhile, not one run per event.
        #expect(reports.count < 100)
        #expect(seen.events.contains { $0.phase == .writing && $0.total > 0 })
    }

    @Test func searchWhileAnotherTaskWritesNeverFails() async throws {
        let env = try TestVault()
        try Self.generate(env, notes: 600, attachments: 5)
        let index = try env.openIndex()
        let indexer = VaultIndexer(vault: env.vault, index: index)
        let syncing = Task { try await indexer.sync() }
        var searches = 0
        while searches < 200 {
            let hits = try await index.search("lorem ipsum", limit: 20)
            #expect(hits.count <= 20)
            _ = try await index.allTasks()
            searches += 1
            if searches > 20, (try? await index.stats().notes) == 600 { break }
        }
        _ = try await syncing.value
        #expect(try await index.search("lorem ipsum", limit: 20).count == 20)
    }

    @Test func combinedSearchWhileTheIndexerAndTheEnricherWriteNeverFails() async throws {
        let env = try TestVault()
        try Self.generate(env, notes: 600, attachments: 5)
        let index = try env.openIndex()
        let indexer = VaultIndexer(vault: env.vault, index: index)
        let embedder = FakeEmbedder()
        let enricher = IndexEnricher(vault: env.vault, index: index, embedder: embedder, extractor: nil)
        let syncing = Task { try await indexer.sync() }
        let enriching = Task {
            for _ in 0..<5 {
                _ = try await enricher.run()
                try await Task.sleep(for: .milliseconds(100))
            }
        }
        for _ in 0..<150 {
            _ = try await index.hybridSearch("lorem ipsum", embedder: embedder, mode: .hybrid, limit: 20)
            try await index.scrub()
        }
        _ = try await syncing.value
        try await enriching.value
    }

    @Test func errorsHaveReadableDescriptions() {
        for error in [
            IndexError.unavailable("x"), .corrupted("x"), .missingCapability("x"), .database("SQLITE_BUSY"),
        ] {
            let text = error.localizedDescription
            #expect(!text.contains("IndexKit"))
            #expect(!text.contains("error 3"))
            #expect(text == error.errorDescription)
            #expect(error.failureReason != nil)
        }
        #expect(IndexError.database("SQLITE_BUSY").failureReason == "SQLITE_BUSY")
    }
}

private final class ProgressLog: @unchecked Sendable {
    private let lock = NSLock()
    private var all: [IndexProgress] = []
    func add(_ progress: IndexProgress) { lock.withLock { all.append(progress) } }
    var events: [IndexProgress] { lock.withLock { all } }
}

private final class ReportLog: @unchecked Sendable {
    private let lock = NSLock()
    private var reports: [IndexReport] = []
    func add(_ result: Result<IndexReport, Error>) {
        if case .success(let report) = result { lock.withLock { reports.append(report) } }
    }
    var count: Int { lock.withLock { reports.count } }
    var added: Int { lock.withLock { reports.reduce(0) { $0 + $1.added } } }
}
