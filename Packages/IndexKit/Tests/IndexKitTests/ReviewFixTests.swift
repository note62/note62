import Foundation
import GRDB
import TasksKit
import Testing
import VaultKit

@testable import IndexKit

/// Regressions found in the review of the first version.
struct ReviewFixTests {
    let env: TestVault
    let index: VaultIndex
    let indexer: VaultIndexer

    init() throws {
        env = try TestVault()
        index = try env.openIndex()
        indexer = VaultIndexer(vault: env.vault, index: index)
    }

    // MARK: A folder replaced by a file and the other way round

    @Test(arguments: [
        [VaultChange.subtreeChanged("a.md")],
        [VaultChange.changed("a.md")],
        [VaultChange.subtreeChanged("a.md"), VaultChange.changed("a.md")],
        [VaultChange.rescan],
    ])
    func aFolderReplacedByAFile(events: [VaultChange]) async throws {
        try env.write("a.md/x.md", "# X\n")
        try env.write("a.md/sub/y.md", "# Y\n")
        try await indexer.sync()
        #expect(try await index.notes().count == 2)
        try FileManager.default.removeItem(atPath: env.path("a.md"))
        try env.write("a.md", "# Nová poznámka a\n")
        try await indexer.apply(events)
        #expect(try await index.notes().map(\.path) == ["a.md"])
        #expect(try await index.search("nová").count == 1)
    }

    @Test(arguments: [
        [VaultChange.subtreeChanged("a.md")],
        [VaultChange.changed("a.md")],
        [VaultChange.rescan],
    ])
    func aFileReplacedByAFolder(events: [VaultChange]) async throws {
        try env.write("a.md", "# A\n")
        try await indexer.sync()
        try FileManager.default.removeItem(atPath: env.path("a.md"))
        try env.write("a.md/x.md", "# X\n")
        try await indexer.apply(events)
        #expect(try await index.notes().map(\.path) == ["a.md/x.md"])
    }

    @Test func aFileReplacedByAFolderReportedOnlyForTheFileKeepsTheOldRecordsAway() async throws {
        // the folder `d` is replaced by a file `d`; only the event of the file arrives
        try env.write("d/x.md", "# X\n")
        try env.writeData("d.png", Data([1]))
        try await indexer.sync()
        try FileManager.default.removeItem(atPath: env.path("d"))
        try env.writeData("d", Data([2]))
        try await indexer.apply([.changed("d")])
        #expect(try await index.notes().isEmpty)
        #expect(try await index.attachments().map(\.path).sorted() == ["d", "d.png"])
    }

    // MARK: Task identities across an interrupted run

    @Test func aCancelledRunStillReconcilesAMovedTask() async throws {
        try env.write("a.md", "# A\n")
        try env.write("z.md", "# Z\n\n- [ ] Vyřídit pojistku @2026-12-18 !!\n")
        try await indexer.sync()
        let note = try #require(await index.note(atPath: "z.md"))
        let original = try #require(await index.tasks(inNote: note.id).first).id

        // The task is cut from z.md and pasted into a.md; a run that handles a.md first is interrupted
        // after the transaction of a.md (as a cancellation between two batches would).
        try env.write("z.md", "# Z\n")
        try env.write("a.md", "# A\n\n- [ ] Vyřídit pojistku @2026-12-18 !!\n")
        let data = try Data(contentsOf: URL(fileURLWithPath: env.path("a.md")))
        let attributes = try FileManager.default.attributesOfItem(atPath: env.path("a.md"))
        let parsed = NoteParser.parse(
            text: String(bytes: data, encoding: .utf8) ?? "", path: "a.md",
            mtime: (attributes[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0, size: data.count,
            hash: sha256Hex(data))
        try await index.write { db in
            var state = WriteState()
            try IndexWriter.apply(NoteWrite(kind: .parsed(parsed)), db: db, now: 1, state: &state)
            try IndexWriter.resolveLinks(db: db, state: &state)
        }
        let first = try #require(await index.note(atPath: "a.md"))
        let created = try #require(await index.tasks(inNote: first.id).first).id
        #expect(created != original)

        try await indexer.sync()  // z.md is processed now, its task is orphaned and a.md's task takes the id
        #expect(try await index.tasks(inNote: first.id).first?.id == original)
        #expect(try await index.count("pending_tasks") == 0)
    }

    @Test func aRealCancellationBetweenBatchesKeepsTheIdentityOfMovedTasks() async throws {
        for number in 0..<60 { try env.write(String(format: "n%02d.md", number), "# \(number)\n") }
        try env.write("z.md", "# Z\n\n- [ ] Vyřídit pojistku @2026-12-18 !!\n")
        var configuration = VaultIndexer.Configuration()
        configuration.batchSize = 1
        let slow = VaultIndexer(vault: env.vault, index: index, configuration: configuration)
        try await slow.sync()
        let z = try #require(await index.note(atPath: "z.md"))
        let original = try #require(await index.tasks(inNote: z.id).first).id
        // every note changes so that the run has many batches; the task moves from z.md to a.md
        for number in 0..<60 { try env.write(String(format: "n%02d.md", number), "# \(number) změna\n") }
        try env.write("a.md", "# A\n\n- [ ] Vyřídit pojistku @2026-12-18 !!\n")
        try env.write("z.md", "# Z\n")
        let task = Task { try await slow.sync() }
        while try await index.note(atPath: "a.md") == nil { try await Task.sleep(for: .milliseconds(1)) }
        task.cancel()
        _ = await task.result
        try await slow.sync()
        let a = try #require(await index.note(atPath: "a.md"))
        #expect(try await index.tasks(inNote: a.id).first?.id == original)
    }

    // MARK: Aliases

    @Test func aliasesThatFoldToTheSameKeyAreNotAmbiguous() async throws {
        try env.write("p.md", "---\naliases: [Project, project, PROJECT]\n---\n# P\n")
        try env.write("q.md", "Odkaz [[project]] a [[Project]]\n")
        try await indexer.sync()
        let target = try #require(await index.note(atPath: "p.md"))
        let source = try #require(await index.note(atPath: "q.md"))
        #expect(try await index.links(fromNote: source.id).map(\.resolution) == [.note(target.id), .note(target.id)])
        #expect(try await index.backlinks(to: target.id).count == 2)
        // two different notes with the alias stay ambiguous
        try env.write("r.md", "---\naliases: [project]\n---\n# R\n")
        try await indexer.apply([.changed("r.md")])
        #expect(try await index.links(fromNote: source.id).map(\.resolution) == [.ambiguous, .ambiguous])
    }

    // MARK: Context of a comment

    @Test func aTaskThatOpensACommentIsReadTheWayTheNoteReadsIt() async throws {
        let text = """
            - [ ] visible %% @2026-12-11 !! #hidden ^hid
            commented text
            %%
            - [ ] other @2026-12-11
            > - [ ] quoted %% @2026-12-12
            > more
            %%
            """
        try env.write("a.md", text + "\n")
        try await indexer.sync()
        let note = try #require(await index.note(atPath: "a.md"))
        let stored = try await index.tasks(inNote: note.id)
        let truth = TaskItem.parseAll(in: text + "\n")
        #expect(stored.count == truth.count)
        for (indexed, expected) in zip(stored, truth) {
            #expect(indexed.line == expected.lineNumber)
            #expect(indexed.task.due == expected.due)
            #expect(indexed.task.priority == expected.priority)
            #expect(indexed.task.tags == expected.tags)
            #expect(indexed.task.blockID == expected.blockID)
            #expect(indexed.task.text == expected.text)
        }
        #expect(stored[0].task.due == nil)
        let context = TaskViewContext(today: try #require(TaskDate("2026-12-11")))
        let noDate = try await index.tasks(TaskQuery(view: .noDate), context: context).flatMap(\.tasks)
        #expect(noDate.map(\.line) == [0, 4])
        #expect(try await index.tasks(TaskQuery(view: .today), context: context).flatMap(\.tasks).map(\.line) == [3])
    }

    // MARK: Deep sync

    @Test func deepSyncReadsAFileThatWasNotUTF8() async throws {
        try env.writeData("a.md", Data([0x23, 0x20, 0xFF, 0x0A]))
        try await indexer.sync()
        #expect(try await index.note(atPath: "a.md") == nil)
        let url = URL(fileURLWithPath: env.path("a.md"))
        let stamp = try #require(try FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate] as? Date)
        try Data("# a\n".utf8).write(to: url)  // the same length
        try FileManager.default.setAttributes([.modificationDate: stamp], ofItemAtPath: url.path)
        try await indexer.sync()
        #expect(try await index.note(atPath: "a.md") == nil)  // nothing tells it changed
        let report = try await indexer.sync(deep: true)
        #expect(report.added == 1)
        #expect(try await index.note(atPath: "a.md")?.title == "a")
        #expect(try await index.issues().isEmpty)
    }

    // MARK: Folders of a query

    @Test(arguments: ["/Projects/", "Projects", "//Projects//", "/Projects//Kolo/", "/", "", "Projects/Kolo"])
    func queryFoldersAreReadLikeTasksKitReadsThem(folder: String) async throws {
        try env.write("Projects/a.md", "- [ ] V projektu @2026-12-01\n")
        try env.write("Projects/Kolo/b.md", "- [ ] V kole @2026-12-01\n")
        try env.write("Other/c.md", "- [ ] Jinde @2026-12-01\n")
        try env.write("Projects.md", "- [ ] Soubor stejného jména @2026-12-01\n")
        try await indexer.sync()
        let context = TaskViewContext(today: try #require(TaskDate("2026-12-10")))
        let query = TaskQuery(view: .overdue, folder: folder)
        let result = try await index.tasks(query, context: context).flatMap(\.tasks).map(\.notePath)
        let reference = try await index.evaluate(query, context: context, prefilter: false).flatMap(\.tasks).map(
            \.notePath)
        #expect(result == reference)
        #expect(
            VaultIndex.normalizedFolder(folder)
                == (folder.split(separator: "/").joined(separator: "/").isEmpty
                    ? nil : folder.split(separator: "/").joined(separator: "/")))
    }
}

/// The SQL prefilter of the task views may never leave out what `TaskQuery.evaluate` would return.
struct TaskPrefilterTests {
    private static let lines = [
        "- [ ] Otevřený @2026-12-%02d", "- [ ] Bez termínu", "- [@] Rozdělaný @2026-12-%02d !!",
        "- [x] Hotový done:2026-12-%02d",
        "- [-] Zrušený @2026-12-%02d done:2026-12-%02d", "- [ ] S časem @2026-12-%02d 9:30 every week #kolo",
        "- [ ] Prioritní @2026-12-%02d !!! #oblast/dilna", "- [ ] V komentáři %% @2026-12-%02d !!",
        "- [ ] same %% #kolo @2026-12-%02d", "%%",
        "ještě v komentáři\n%%",
        "> - [ ] V citaci @2026-12-%02d #Kolo", "- [x] Hotový s termínem @2026-12-%02d done:2026-12-%02d",
        "- [ ] Rodič @2026-12-%02d\n  - [x] Dítě\n  - [ ] Dítě 2", "- [ ] Blok @2026-12-%02d ^b1",
    ]

    private static func randomText(_ random: inout SeededGenerator) -> String {
        var text = ""
        for _ in 0..<Int.random(in: 1...6, using: &random) {
            let template = lines.randomElement(using: &random)!
            let days = (0..<3).map { _ in Int.random(in: 1...28, using: &random) }
            text += String(format: template, days[0], days[1], days[2]) + "\n"
        }
        return text
    }

    private static func randomQuery(_ random: inout SeededGenerator) -> TaskQuery {
        let folders: [String?] = [
            nil, "A", "/A/", "A//B", "/", "", "Čé", "A/", "//", "C\u{30C}e\u{301}/", "A/B/", "Neexistuje",
        ]
        let tags: [String?] = [nil, "kolo", "Kolo", "oblast/dilna", "neexistuje"]
        var query = TaskQuery(
            view: TaskView.allCases.randomElement(using: &random)!, folder: folders.randomElement(using: &random)!,
            tag: tags.randomElement(using: &random)!,
            priority: Bool.random(using: &random) ? nil : TaskPriority.allCases.randomElement(using: &random),
            include: Set([TaskState.done, .cancelled].filter { _ in Bool.random(using: &random) }),
            limit: [nil, nil, 0, 1, 3, 100].randomElement(using: &random)!)
        query.upcomingDays = Int.random(in: -1...30, using: &random)
        query.doneDays = Int.random(in: -1...40, using: &random)
        return query
    }

    @Test(arguments: [11, 12, 13] as [UInt64])
    func prefilterNeverDropsWhatEvaluateReturns(seed: UInt64) async throws {
        var random = SeededGenerator(state: seed)
        let env = try TestVault()
        for folder in ["", "A", "A/B", "Čé", "C"] {
            for number in 0..<3 {
                try env.write((folder.isEmpty ? "" : folder + "/") + "n\(number).md", Self.randomText(&random))
            }
        }
        let index = try env.openIndex()
        try await VaultIndexer(vault: env.vault, index: index).sync()

        // the truth: every note read as a whole by TasksKit
        var entries: [TaskEntry] = []
        for note in try await index.notes() {
            let text = try env.vault.readNote(at: note.path)
            entries += TaskItem.parseAll(in: text).map { TaskEntry(notePath: note.path, task: $0) }
        }
        for round in 0..<120 {
            let query = Self.randomQuery(&random)
            let today = try #require(TaskDate(year: 2026, month: 12, day: Int.random(in: 1...28, using: &random)))
            let context = TaskViewContext(today: today)
            let truth = query.evaluate(entries, context: context).map { group in
                group.entries.map { "\($0.notePath):\($0.task.lineNumber)" }
            }
            let filtered = try await index.tasks(query, context: context).map { group in
                group.tasks.map { "\($0.notePath):\($0.line)" }
            }
            let unfiltered = try await index.evaluate(query, context: context, prefilter: false).map { group in
                group.tasks.map { "\($0.notePath):\($0.line)" }
            }
            #expect(filtered == truth, "seed \(seed), round \(round), \(query), today \(today)")
            #expect(unfiltered == truth, "seed \(seed), round \(round), unfiltered")
        }
    }
}
