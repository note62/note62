import Foundation
import GRDB
import TasksKit
import Testing
import VaultKit

@testable import IndexKit

struct RobustnessTests {
    // MARK: Cache semantics

    @Test func aDamagedDatabaseIsRebuilt() async throws {
        let env = try TestVault(copying: TestVault.sampleVault)
        var index: VaultIndex? = try env.openIndex()
        try await VaultIndexer(vault: env.vault, index: index!).sync()
        let notes = try await index!.stats().notes
        let file = index!.databaseURL
        index = nil
        // overwrite the middle of the file with garbage and drop the write-ahead log
        let handle = try FileHandle(forUpdating: file)
        try handle.seek(toOffset: 100)
        try handle.write(contentsOf: Data(repeating: 0x5A, count: 20_000))
        try handle.close()
        try? FileManager.default.removeItem(atPath: file.path + "-wal")
        try? FileManager.default.removeItem(atPath: file.path + "-shm")

        let reopened = try env.openIndex()
        #expect(reopened.wasRebuilt)
        #expect(try await reopened.stats().notes == 0)
        try await VaultIndexer(vault: env.vault, index: reopened).sync()
        #expect(try await reopened.stats().notes == notes)
    }

    @Test func aFileThatIsNoDatabaseIsReplaced() async throws {
        let env = try TestVault()
        try FileManager.default.createDirectory(at: env.indexDirectory, withIntermediateDirectories: true)
        try Data("this is not sqlite, just text that is long enough".utf8).write(
            to: env.indexDirectory.appendingPathComponent("index.sqlite"))
        let index = try env.openIndex()
        #expect(index.wasRebuilt)
        try env.write("a.md", "# A\n")
        try await VaultIndexer(vault: env.vault, index: index).sync()
        #expect(try await index.stats().notes == 1)
    }

    @Test func aNewerSchemaIsRebuilt() async throws {
        let env = try TestVault()
        var index: VaultIndex? = try env.openIndex()
        let file = index!.databaseURL
        try await index!.write { db in
            try db.execute(sql: "INSERT INTO grdb_migrations(identifier) VALUES ('v99-from-the-future')")
        }
        index = nil
        let reopened = try env.openIndex()
        #expect(reopened.wasRebuilt)
        #expect(reopened.rebuildReason?.contains("newer") == true)
        _ = file
    }

    @Test func anotherContentVersionOrVaultIsRebuilt() async throws {
        let env = try TestVault()
        var index: VaultIndex? = try env.openIndex()
        try await index!.write { db in try db.execute(sql: "UPDATE meta SET value = '0' WHERE key = 'contentVersion'") }
        index = nil
        #expect(try env.openIndex().wasRebuilt)
        index = try env.openIndex()
        #expect(index?.wasRebuilt == false)
        try await index!.write { db in
            try db.execute(sql: "UPDATE meta SET value = ? WHERE key = 'vaultID'", arguments: [UUID().uuidString])
        }
        index = nil
        #expect(try env.openIndex().wasRebuilt)
    }

    /// Links to `.mermaid` and `.plantuml` files were stored as links to notes by the version 9 of the contents.
    @Test func anIndexWithTheLinksOfTheVersionBeforeDiagramsIsRebuilt() async throws {
        let env = try TestVault()
        var index: VaultIndex? = try env.openIndex()
        try await index!.write { db in try db.execute(sql: "UPDATE meta SET value = '9' WHERE key = 'contentVersion'") }
        index = nil
        #expect(try env.openIndex().wasRebuilt)
    }

    @Test func rebuildingNeverTouchesTheHistory() async throws {
        let env = try TestVault()
        let history = env.indexDirectory.deletingLastPathComponent().appendingPathComponent(
            "history", isDirectory: true)
        try FileManager.default.createDirectory(at: history, withIntermediateDirectories: true)
        try Data("version".utf8).write(to: history.appendingPathComponent("1.json"))
        try FileManager.default.createDirectory(at: env.indexDirectory, withIntermediateDirectories: true)
        try Data("garbage garbage garbage garbage".utf8).write(
            to: env.indexDirectory.appendingPathComponent("index.sqlite"))
        let index = try env.openIndex()
        #expect(index.wasRebuilt)
        try await index.erase()
        #expect(FileManager.default.fileExists(atPath: history.appendingPathComponent("1.json").path))
    }

    @Test func theDefaultLocationIsOutsideTheVault() throws {
        let id = UUID()
        let directory = try VaultIndex.defaultDirectory(for: id)
        #expect(directory.path.hasSuffix("Note62/\(id.uuidString.lowercased())/index"))
    }

    @Test func readOnlyModeNeverCreatesOrChanges() async throws {
        let env = try TestVault()
        #expect(throws: IndexError.self) {
            try VaultIndex.open(vault: env.vault, directory: env.indexDirectory, mode: .readOnly)
        }
        #expect(!FileManager.default.fileExists(atPath: env.indexDirectory.path))
        try env.write("a.md", "# Alfa\n")
        let writer = try env.openIndex()
        try await VaultIndexer(vault: env.vault, index: writer).sync()
        let reader = try VaultIndex.open(vault: env.vault, directory: env.indexDirectory, mode: .readOnly)
        #expect(try await reader.stats().notes == 1)
        #expect(try await reader.search("alfa").count == 1)
        await #expect(throws: IndexError.self) { try await reader.erase() }
    }

    // MARK: Concurrency

    @Test func readersSeeConsistentSnapshotsWhileTheIndexerWrites() async throws {
        let env = try TestVault()
        for number in 0..<600 {
            try env.write(
                "n\(number).md",
                "# Poznámka \(number)\n\nText úkol [[n\((number + 1) % 600)]] #tag\(number % 7)\n- [ ] Úkol \(number)\n"
            )
        }
        let index = try env.openIndex()
        var configuration = VaultIndexer.Configuration()
        configuration.batchSize = 20
        let indexer = VaultIndexer(vault: env.vault, index: index, configuration: configuration)
        let finished = Finished()
        let writing = Task {
            defer { finished.set() }
            return try await indexer.sync()
        }
        var snapshots = 0
        while !finished.isSet {
            // within one read transaction every table agrees
            let consistent = try await index.read { db -> Bool in
                let notes = try Int.fetchOne(db, sql: "SELECT count(*) FROM notes") ?? 0
                let fts = try Int.fetchOne(db, sql: "SELECT count(*) FROM notes_fts") ?? 0
                let tasks = try Int.fetchOne(db, sql: "SELECT count(*) FROM tasks") ?? 0
                let headings = try Int.fetchOne(db, sql: "SELECT count(*) FROM headings") ?? 0
                let orphanLinks =
                    try Int.fetchOne(
                        db,
                        sql:
                            "SELECT count(*) FROM links l WHERE NOT EXISTS (SELECT 1 FROM notes n WHERE n.id = l.from_note)"
                    ) ?? 0
                return notes == fts && tasks == notes && headings == notes && orphanLinks == 0
            }
            #expect(consistent)
            _ = try await index.search("úkol")
            snapshots += 1
            try await Task.sleep(for: .milliseconds(2))
        }
        _ = try await writing.value
        #expect(snapshots > 0)
        #expect(try await index.stats().notes == 600)
        #expect(try await index.stats().unresolvedLinks == 0)
    }

    @Test func runsDoNotOverlap() async throws {
        let env = try TestVault()
        for number in 0..<200 { try env.write("n\(number).md", "# \(number)\n") }
        let index = try env.openIndex()
        let indexer = VaultIndexer(vault: env.vault, index: index)
        async let first = indexer.sync()
        async let second = indexer.sync()
        async let third = indexer.apply([.rescan])
        let reports = try await [first, second, third]
        #expect(reports.map(\.added).reduce(0, +) == 200)
        #expect(try await index.stats().notes == 200)
    }

    @Test func cancellationStopsBetweenBatchesAndTheNextRunContinues() async throws {
        let env = try TestVault()
        for number in 0..<500 {
            try env.write("n\(number).md", "# \(number)\n\n- [ ] úkol \(number)\n[[n\(number + 1)]]\n")
        }
        let index = try env.openIndex()
        var configuration = VaultIndexer.Configuration()
        configuration.batchSize = 10
        let indexer = VaultIndexer(vault: env.vault, index: index, configuration: configuration)
        let task = Task { try await indexer.sync() }
        while try await index.stats().notes < 30 { try await Task.sleep(for: .milliseconds(1)) }
        task.cancel()
        _ = await task.result
        let partial = try await index.stats()
        #expect(partial.notes >= 30)
        // what is there is complete
        let expectedNotes = partial.notes
        let counts = try await index.read { db in
            (
                try Int.fetchOne(db, sql: "SELECT count(*) FROM notes_fts"),
                try Int.fetchOne(db, sql: "SELECT count(*) FROM tasks")
            )
        }
        #expect(counts.0 == expectedNotes)
        #expect(counts.1 == expectedNotes)
        let report = try await indexer.sync()
        #expect(report.added + partial.notes >= 500)
        let full = try await index.dump()
        let reference = try VaultIndex.open(
            vault: env.vault, directory: env.indexDirectory.appendingPathComponent("ref"))
        try await VaultIndexer(vault: env.vault, index: reference).sync()
        let expected = try await reference.dump()
        #expect(full == expected)
    }

    @Test func aFailureLeavesNoHalfWrittenNote() async throws {
        let env = try TestVault()
        let index = try env.openIndex()
        try env.write("a.md", "# A\n\n- [ ] x\n")
        try await VaultIndexer(vault: env.vault, index: index).sync()
        let before = try await index.dump()
        // a transaction that fails after writing a note is rolled back as a whole
        let note = NoteParser.parse(text: "# B\n- [ ] y\n", path: "b.md", mtime: 1, size: 1, hash: "h")
        await #expect(throws: Error.self) {
            try await index.write { db in
                var state = WriteState()
                try IndexWriter.apply(NoteWrite(kind: .parsed(note)), db: db, now: 0, state: &state)
                try db.execute(sql: "INSERT INTO no_such_table VALUES (1)")
            }
        }
        #expect(try await index.dump() == before)
    }

    // MARK: Watching

    @Test func followsAWatcher() async throws {
        let env = try TestVault()
        let index = try env.openIndex()
        let indexer = VaultIndexer(vault: env.vault, index: index)
        let watcher = env.vault.makeWatcher(backend: .polling(interval: 0.05))
        let stream = try watcher.startStream()
        try await indexer.sync()
        let follower = Task { await indexer.follow(stream) }
        try env.write("nova.md", "# Nová poznámka\n\nžluťoučký\n")
        try await eventually { try await index.search("zlutoucky").count == 1 }
        let original = try #require(await index.note(atPath: "nova.md")?.id)
        try env.move("nova.md", "Složka/jina.md")
        try await eventually { try await index.note(atPath: "Složka/jina.md") != nil }
        #expect(try await index.note(atPath: "Složka/jina.md")?.id == original)
        try env.remove("Složka/jina.md")
        try await eventually { try await index.stats().notes == 0 }
        follower.cancel()
        watcher.stop()
    }

    private func eventually(line: UInt = #line, _ condition: @escaping () async throws -> Bool) async throws {
        for _ in 0..<400 {
            if try await condition() { return }
            try await Task.sleep(for: .milliseconds(25))
        }
        Issue.record("the condition did not become true (line \(line))")
    }

    // MARK: Views and queries

    @Test func taskViewsOverTheIndex() async throws {
        let env = try TestVault()
        let index = try env.openIndex()
        try env.write(
            "a.md",
            """
            - [ ] Dnes @2026-12-10 !!
            - [ ] Včera @2026-12-09
            - [ ] Za týden @2026-12-17 #kolo
            - [@] Rozdělané @2026-12-12
            - [x] Hotovo done:2026-12-08
            - [ ] Bez termínu

            """)
        try env.write("b.md", "- [ ] Dnes taky @2026-12-10\n- [ ] Dnes @2026-12-10 !!\n")
        try await VaultIndexer(vault: env.vault, index: index).sync()
        let context = TaskViewContext(today: try #require(TaskDate("2026-12-10")))
        let today = try await index.tasks(TaskQuery(view: .today), context: context)
        #expect(today.map(\.kind) == [.overdue, .today])
        #expect(today[0].tasks.map(\.task.text) == ["Včera"])
        #expect(today[1].tasks.map(\.task.text) == ["Dnes", "Dnes", "Dnes taky"])
        #expect(today[1].tasks.map(\.notePath) == ["a.md", "b.md", "b.md"])
        #expect(today[1].tasks.map(\.line) == [0, 1, 0])
        let upcoming = try await index.tasks(TaskQuery(view: .upcoming), context: context)
        #expect(upcoming.flatMap(\.tasks).map(\.task.text) == ["Rozdělané", "Za týden"])
        #expect(try await index.tasks(TaskQuery(view: .inProgress), context: context).flatMap(\.tasks).count == 1)
        #expect(try await index.tasks(TaskQuery(view: .noDate), context: context).flatMap(\.tasks).count == 1)
        #expect(try await index.tasks(TaskQuery(view: .done), context: context).flatMap(\.tasks).count == 1)
        let tagged = try await index.tasks(TaskQuery(view: .tag, tag: "kolo"), context: context)
        #expect(tagged.flatMap(\.tasks).map(\.task.text) == ["Za týden"])
        // identical texts in a note keep their own ids and lines
        let ids = try await index.tasks(TaskQuery(view: .today), context: context).flatMap(\.tasks).map(\.id)
        #expect(Set(ids).count == ids.count)
    }

    @Test func theTimeOfADueDateSurvivesTheIndex() async throws {
        let env = try TestVault()
        let index = try env.openIndex()
        try env.write("a.md", "- [ ] Schůzka @2026-12-10 9:30\n- [ ] Později @2026-12-11\n")
        try await VaultIndexer(vault: env.vault, index: index).sync()
        let note = try #require(await index.note(atPath: "a.md"))
        let tasks = try await index.tasks(inNote: note.id)
        #expect(tasks[0].task.due?.time == TaskTime(hour: 9, minute: 30))
        #expect(tasks[1].task.due?.time == nil)
        let context = TaskViewContext(today: try #require(TaskDate("2026-12-10")))
        let today = try await index.tasks(TaskQuery(view: .today), context: context)
        #expect(today.flatMap(\.tasks).map(\.task.text) == ["Schůzka"])
        #expect(try await index.hasTimeFlags() == [true, false])
    }

    @Test func sha256IsTheUsualOne() {
        #expect(sha256Hex(Data("abc".utf8)) == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        #expect(sha256Hex(Data()) == "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
    }

    @Test func subtasksAreCounted() async throws {
        let env = try TestVault()
        let index = try env.openIndex()
        try env.write("a.md", "- [ ] Rodič\n  - [x] Dítě 1\n  - [ ] Dítě 2\n")
        try await VaultIndexer(vault: env.vault, index: index).sync()
        let note = try #require(await index.note(atPath: "a.md"))
        let tasks = try await index.tasks(inNote: note.id)
        #expect(tasks[0].subtaskCount == 2)
        #expect(tasks[0].completedSubtaskCount == 1)
        #expect(tasks[1].parentLine == 0)
    }

    @Test func notesInFolderAndAttachments() async throws {
        let env = try TestVault()
        let index = try env.openIndex()
        try env.write("A/a.md", "# a\n")
        try env.write("A/B/b.md", "# b\n")
        try env.write("AA/c.md", "# c\n")
        try env.writeData("A/obr.png", Data([1]))
        let indexer = VaultIndexer(vault: env.vault, index: index)
        try await indexer.sync()
        #expect(try await index.notes(inFolder: "A").map(\.path) == ["A/B/b.md", "A/a.md"])
        #expect(try await index.notes().count == 3)
        let attachments = try await index.attachments()
        #expect(attachments.map(\.path) == ["A/obr.png"])
        #expect(attachments.first?.kind == "image")
    }

    @Test func linksToAttachmentsFollowTheFile() async throws {
        let env = try TestVault()
        let index = try env.openIndex()
        let indexer = VaultIndexer(vault: env.vault, index: index)
        try env.write("a.md", "![[obr.png]] ![](x/obr.png)\n")
        try await indexer.sync()
        let note = try #require(await index.note(atPath: "a.md"))
        #expect(try await index.links(fromNote: note.id).map(\.resolution) == [.unresolved, .unresolved])
        try env.writeData("x/obr.png", Data([1]))
        try await indexer.apply([.changed("x/obr.png")])
        #expect(
            try await index.links(fromNote: note.id).map(\.resolution) == [
                .attachment("x/obr.png"), .attachment("x/obr.png"),
            ])
        try env.remove("x/obr.png")
        try await indexer.apply([.changed("x/obr.png")])
        #expect(try await index.links(fromNote: note.id).map(\.resolution) == [.unresolved, .unresolved])
    }

    @Test func ftsQueryBuilding() {
        #expect(FTSQuery.match("úkol", prefixLast: true) == "\"úkol\"*")
        #expect(FTSQuery.match("a b", prefixLast: false) == "\"a\" \"b\"")
        #expect(FTSQuery.match("\"dva slova\" x", prefixLast: true) == "\"dva slova\" \"x\"*")
        #expect(FTSQuery.match("  ", prefixLast: true) == nil)
        #expect(FTSQuery.match("-- ++", prefixLast: true) == nil)
        #expect(FTSQuery.match("a\"b", prefixLast: false) == "\"a\" \"b\"")
    }

    @Test func sqliteHasWhatTheIndexNeeds() throws {
        try VaultIndex.checkCapabilities()
    }
}

/// A flag that a task sets when it is finished.
final class Finished: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false

    var isSet: Bool {
        lock.lock()
        defer { lock.unlock() }
        return value
    }

    func set() {
        lock.lock()
        value = true
        lock.unlock()
    }
}
