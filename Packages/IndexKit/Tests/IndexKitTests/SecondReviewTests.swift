import Foundation
import MarkdownKit
import TasksKit
import Testing
import VaultKit

@testable import IndexKit

/// Regressions of the second round of the review.
struct SecondReviewTests {
    let env: TestVault
    let index: VaultIndex
    let indexer: VaultIndexer

    init() throws {
        env = try TestVault()
        index = try env.openIndex()
        indexer = VaultIndexer(vault: env.vault, index: index)
    }

    private func write(_ path: String, _ text: String) async throws {
        try env.write(path, text)
        try await indexer.apply([.changed(path)])
    }

    // MARK: Completing a recurring task elsewhere

    @Test(arguments: [
        "- [ ] Zalít květiny every week\n",
        "- [ ] Zalít květiny @2026-12-10 every week\n",
        "- [ ] Zalít květiny @2026-12-10 18:00 every 2 weeks #dum !!\n",
        "# Nadpis\n\n- [@] Zalít květiny every day\n- [ ] Jiný úkol every day\n",
    ])
    func theOutputOfCompleteRecurringKeepsTheIdentityOnTheCompletedLine(text: String) async throws {
        try await write("a.md", text)
        let note = try #require(await index.note(atPath: "a.md"))
        let before = try await index.tasks(inNote: note.id)
        let line = try #require(before.first { $0.task.text == "Zalít květiny" }).line
        let original = try #require(before.first { $0.line == line }).id
        let others = before.filter { $0.line != line }

        let today = try #require(TaskDate("2026-12-12"))
        let completion = try #require(TaskItem.completeRecurring(in: text, line: line, today: today))
        try await write("a.md", completion.text)

        let after = try await index.tasks(inNote: note.id)
        let completed = try #require(after.first { $0.line == completion.completedLine })
        let reopened = try #require(after.first { $0.line == completion.openLine })
        #expect(completed.task.state == .done)
        #expect(completed.id == original)
        #expect(reopened.task.state != .done)
        #expect(reopened.id != original)
        // the other tasks of the note are untouched
        for other in others {
            let moved = after.first { $0.task.text == other.task.text }
            #expect(moved?.id == other.id)
        }
    }

    @Test func matcherPairsACompletionWithoutADueDate() {
        func column(_ status: String, due: String?, done: String?) -> TaskColumns {
            TaskColumns(
                status: status, text: "Zalít", due: due, priority: nil, recurrence: "1 week", doneDate: done, tags: [],
                blockID: nil)
        }
        let old = [StoredTask(id: "orig", columns: column(" ", due: nil, done: nil), line: 0)]
        let new = [column(" ", due: "2026-12-19", done: nil), column("x", due: nil, done: "2026-12-12")]
        #expect(TaskIdentityMatcher.assign(noteID: "n", old: old, new: new, lines: [0, 1]) == [nil, "orig"])
    }

    // MARK: Equal lines with another meaning

    @Test func equalLinesWithAnotherCommentContextAreToldApart() async throws {
        let text = """
            - [ ] same %% #visible @2026-12-11
            %%
            - [ ] same %% #visible @2026-12-11

            """
        try await write("a.md", text)
        let truth = TaskItem.parseAll(in: text)
        #expect(truth.map(\.tags) == [[], ["visible"]])
        let context = TaskViewContext(today: try #require(TaskDate("2026-12-11")))
        let tagged = try await index.tasks(TaskQuery(view: .tag, tag: "visible"), context: context).flatMap(\.tasks)
        #expect(tagged.map(\.line) == [2])
        #expect(tagged.first?.task.tags == ["visible"])
        let today = try await index.tasks(TaskQuery(view: .today), context: context).flatMap(\.tasks)
        #expect(today.map(\.line) == [2])
        let note = try #require(await index.note(atPath: "a.md"))
        let all = try await index.tasks(inNote: note.id)
        #expect(Set(all.map(\.id)).count == 2)
        #expect(tagged.first?.id == all.last?.id)
    }

    @Test func identicalTasksKeepTheirOwnIdsAndLinesInAView() async throws {
        try await write("a.md", "- [ ] Stejné @2026-12-01\n- [ ] Stejné @2026-12-01\n- [ ] Stejné @2026-12-01\n")
        let context = TaskViewContext(today: try #require(TaskDate("2026-12-10")))
        let overdue = try await index.tasks(TaskQuery(view: .overdue), context: context).flatMap(\.tasks)
        #expect(overdue.map(\.line) == [0, 1, 2])
        #expect(Set(overdue.map(\.id)).count == 3)
    }

    // MARK: What MarkdownKit and TasksKit say is kept as it is

    @Test func markdownTargetsKeepDecodedWhitespace() async throws {
        try env.write(" A.md", "# Mezera\n")
        try env.write("A.md", "# Bez mezery\n")
        try env.writeData(" i.png", Data([1]))
        try env.write("c.md", "[x](%20A.md) [y](A.md) ![i](%20i.png) ![j](i.png)\n")
        try await indexer.sync()
        let source = try #require(await index.note(atPath: "c.md"))
        let spaced = try #require(await index.note(atPath: " A.md"))
        let plain = try #require(await index.note(atPath: "A.md"))
        let links = try await index.links(fromNote: source.id)
        #expect(links.map(\.target) == [" A.md", "A.md", " i.png", "i.png"])
        #expect(
            links.map(\.resolution) == [.note(spaced.id), .note(plain.id), .attachment(" i.png"), .unresolved])
        #expect(try await index.backlinks(to: spaced.id).count == 1)
        #expect(try await index.backlinks(to: plain.id).count == 1)
    }

    // MARK: Third round

    @Test func aTaskThatOpensACommentIsEditedOutsideTheComment() async throws {
        let text = "- [ ] visible %% comment\nmore\n%%\n- [ ] plain %% closed %% tail\n- [ ] other\n"
        try await write("a.md", text)
        let note = try #require(await index.note(atPath: "a.md"))
        let stored = try await index.tasks(inNote: note.id)
        let truth = TaskItem.parseAll(in: text)
        #expect(stored.count == truth.count)
        for (indexed, expected) in zip(stored, truth) {
            for edit in [
                { (task: inout TaskItem) in task.setPriority(.high) },
                { (task: inout TaskItem) in task.setDue(TaskDue(date: TaskDate(year: 2026, month: 12, day: 1)!)) },
                { (task: inout TaskItem) in task.setDone(TaskDate(year: 2026, month: 12, day: 1)) },
            ] as [(inout TaskItem) -> Void] {
                var left = indexed.task
                var right = expected
                edit(&left)
                edit(&right)
                #expect(left.source == right.source, "line \(indexed.line)")
            }
        }
        var first = stored[0].task
        first.setPriority(.high)
        #expect(first.source.hasSuffix("%% comment") || first.source.contains("!!! %% comment"))
        #expect(!first.source.contains("comment !!!"))
    }

    @Test func relativeWikilinksAreResolvedAgainstTheFolderOfTheNote() async throws {
        try env.write("B.md", "# Kořen\n")
        try env.write("Notes/B.md", "# Vedle\n")
        try env.write("Other/B.md", "# Jiná\n")
        try env.writeData("img.png", Data([1]))
        try env.write(
            "Notes/a.md",
            "[[../B]] [[./B]] [[../../B]] [[../Other/B]] [[Other/../B]] ![[../img.png]] ![[../../img.png]] [[B]] [[./Nove/C]]\n"
        )
        try await indexer.sync()
        let source = try #require(await index.note(atPath: "Notes/a.md"))
        let root = try #require(await index.note(atPath: "B.md"))
        let beside = try #require(await index.note(atPath: "Notes/B.md"))
        let other = try #require(await index.note(atPath: "Other/B.md"))
        let links = try await index.links(fromNote: source.id)
        #expect(
            links.map(\.resolution) == [
                .note(root.id), .note(beside.id), .unresolved, .note(other.id), .note(beside.id),
                .attachment("img.png"), .unresolved, .note(beside.id), .unresolved,
            ])
        #expect(try await index.backlinks(to: root.id).count == 1)
        // the target appears later: the link is resolved again
        try env.write("Notes/Nove/C.md", "# Vnořená\n")
        try await indexer.apply([.changed("Notes/Nove/C.md")])
        let nested = try #require(await index.note(atPath: "Notes/Nove/C.md"))
        #expect(try await index.links(fromNote: source.id).map(\.resolution)[8] == .note(nested.id))
    }

    // MARK: Fifth round

    @Test(arguments: [("z.md", "a.md"), ("a.md", "z.md")], [true, false])
    func aHintForATaskMovedToAnotherNoteIsKeptUntilTheSourceIsProcessed(
        names: (String, String), oneRun: Bool
    ) async throws {
        let (source, destination) = names
        try env.write(source, "# S\n\n- [ ] Vyřídit pojistku @2026-12-18 !!\n- [ ] Zůstává\n")
        try env.write(destination, "# D\n")
        try await indexer.sync()
        let sourceNote = try #require(await index.note(atPath: source))
        let moved = try #require(await index.tasks(inNote: sourceNote.id).first { $0.task.text.hasPrefix("Vyřídit") })
        let staying = try #require(await index.tasks(inNote: sourceNote.id).first { $0.task.text == "Zůstává" })

        // the app moves the task, changes its text and date, and tells the index which id it is
        await indexer.expect([TaskIdentityHint(notePath: destination, line: 2, taskID: moved.id)])
        try env.write(source, "# S\n\n- [ ] Zůstává\n")
        try env.write(destination, "# D\n\n- [ ] Vyřídit pojistku včas @2026-12-30\n")
        if oneRun {
            try await indexer.apply([.changed(source), .changed(destination)])
        } else {
            try await indexer.apply([.changed(destination)])
            try await indexer.apply([.changed(source)])
        }
        let destinationNote = try #require(await index.note(atPath: destination))
        let result = try await index.tasks(inNote: destinationNote.id)
        #expect(result.map(\.id) == [moved.id])
        #expect(result.first?.task.text == "Vyřídit pojistku včas")
        #expect(try await index.tasks(inNote: sourceNote.id).map(\.id) == [staying.id])
        #expect(try await index.count("pending_hints") == 0)
        #expect(try await index.count("orphan_tasks") == 0)
    }

    @Test func aHintCannotTakeAnIdThatTheSourceKeeps() async throws {
        try env.write("a.md", "- [ ] Alfa\n")
        try env.write("b.md", "# B\n")
        try await indexer.sync()
        let aNote = try #require(await index.note(atPath: "a.md"))
        let alfa = try #require(await index.tasks(inNote: aNote.id).first)
        await indexer.expect([TaskIdentityHint(notePath: "b.md", line: 2, taskID: alfa.id)])
        try env.write("b.md", "# B\n\n- [ ] Beta\n")
        try await indexer.apply([.changed("b.md")])
        // the source still has its task, the hint is not used, now or in a later run
        try env.write("a.md", "- [ ] Alfa\n\nText navíc\n")
        try await indexer.apply([.changed("a.md")])
        let b = try #require(await index.note(atPath: "b.md"))
        let beta = try #require(await index.tasks(inNote: b.id).first)
        #expect(beta.id != alfa.id)
        #expect(try await index.task(id: alfa.id)?.notePath == "a.md")
    }

}

extension SecondReviewTests {
    // MARK: A rename that only changes the letter case

    /// Renames `from` to `to` (they differ in letter case only) through a temporary name.
    private func renameCaseOnly(_ from: String, _ to: String) throws {
        try env.move(from, "tmp-\(UUID().uuidString)")
        let temporary = try #require(
            try FileManager.default.contentsOfDirectory(atPath: env.root.path).first { $0.hasPrefix("tmp-") })
        try env.move(temporary, to)
    }

    private var isCaseInsensitive: Bool {
        let probe = "Case-\(UUID().uuidString).txt"
        try? env.write(probe, "x")
        defer { try? env.remove(probe) }
        return env.exists(probe.lowercased())
    }

    @Test(arguments: [
        [VaultChange.changed("a.md"), VaultChange.changed("A.md")],
        [VaultChange.changed("A.md")],
        [VaultChange.changed("a.md")],
        [VaultChange.rescan],
    ])
    func renamingOnlyTheLetterCaseKeepsTheNote(events: [VaultChange]) async throws {
        try env.write("a.md", "# Alfa\n\n- [ ] Úkol @2026-12-18\n- [ ] Úkol @2026-12-18\n")
        try env.write("b.md", "Odkaz [[a]] a [x](a.md)\n")
        try env.writeData("Img.png", Data([1]))
        try await indexer.sync()
        let note = try #require(await index.note(atPath: "a.md"))
        let ids = try await index.tasks(inNote: note.id).map(\.id)
        try renameCaseOnly("a.md", "A.md")
        try renameCaseOnly("Img.png", "img.png")
        try await indexer.apply(events + [.changed("img.png")])
        #expect(try await index.notes().map(\.path).sorted() == ["A.md", "b.md"])
        let renamed = try #require(await index.note(atPath: "A.md"))
        #expect(renamed.id == note.id)
        #expect(try await index.tasks(inNote: renamed.id).map(\.id) == ids)
        #expect(try await index.search("alfa").count == 1)
        #expect(try await index.attachments().map(\.path) == ["img.png"])
        let backlinks = try await index.backlinks(to: renamed.id)
        #expect(backlinks.count == 2)
        #expect(try await index.stats().notes == 2)
    }

    @Test func movingTheNoteByTheAppToAnotherLetterCaseKeepsTheIdentity() async throws {
        try env.write("a.md", "# Alfa\n")
        try await indexer.sync()
        let note = try #require(await index.note(atPath: "a.md"))
        try renameCaseOnly("a.md", "A.md")
        let report = try await indexer.recordMove(from: "a.md", to: "A.md")
        #expect(report.moved == 1)
        #expect(try await index.notes().map(\.path) == ["A.md"])
        #expect(try await index.note(atPath: "A.md")?.id == note.id)
    }

    @Test func renamingAFolderThatOnlyChangesTheLetterCase() async throws {
        try env.write("Projekt/a.md", "# A\n")
        try env.write("Projekt/Pod/b.md", "# B\n")
        try env.writeData("Projekt/obr.png", Data([1]))
        try await indexer.sync()
        let ids = Set(try await index.notes().map(\.id))
        let move = URL(fileURLWithPath: env.path("tmp-folder"))
        try FileManager.default.moveItem(atPath: env.path("Projekt"), toPath: move.path)
        try FileManager.default.moveItem(atPath: move.path, toPath: env.path("projekt"))
        try await indexer.apply([.subtreeChanged("projekt")])
        let paths = try await index.notes().map(\.path).sorted()
        #expect(paths == ["projekt/Pod/b.md", "projekt/a.md"])
        #expect(Set(try await index.notes().map(\.id)) == ids)
        #expect(try await index.attachments().map(\.path) == ["projekt/obr.png"])
    }

    /// On a case-sensitive volume `a.md` and `A.md` are two files: the change of one must not remove the other.
    @Test(arguments: [true, false])
    func aCaseVariantThatStillExistsIsNotRemoved(stillExists: Bool) {
        typealias Indexer = VaultIndexer
        let item = Indexer.DiskItem(path: "a.md", isNote: true, size: 1, mtime: 1)
        let notes = [
            Indexer.NoteRecord(
                rowID: 1, path: "a.md", pathKey: "a.md", mtime: 1, size: 1, hash: "h", fold: "a"),
            Indexer.NoteRecord(
                rowID: 2, path: "A.md", pathKey: "A.md", mtime: 1, size: 1, hash: "h", fold: "a", foldOnly: true),
        ]
        let attachments = [
            Indexer.AttachmentRecord(path: "i.png", pathKey: "i.png", mtime: 1, size: 1, fold: "i.png"),
            Indexer.AttachmentRecord(
                path: "I.png", pathKey: "I.png", mtime: 1, size: 1, fold: "i.png", foldOnly: true),
        ]
        let disk = [
            "a.md": item, "i.png": Indexer.DiskItem(path: "i.png", isNote: false, size: 1, mtime: 1),
        ]
        let difference = Indexer.difference(
            disk: disk, snapshot: Indexer.Snapshot(notes: notes, attachments: attachments), deep: false
        ) { path in stillExists && (path == "A.md" || path == "I.png") }
        #expect(difference.removeNotes == (stillExists ? [] : [2]))
        #expect(difference.removeAttachments == (stillExists ? [] : ["I.png"]))
    }

    /// Needs a case-sensitive volume: `NOTE62_CASE_SENSITIVE_DIR=/Volumes/<volume> swift test` (a disk image made by
    /// `hdiutil create -size 30m -fs "Case-sensitive APFS" -attach`); skipped without it (and on Linux, where
    /// every volume is case-sensitive, the unit test above and the whole suite cover the rule).
    @Test(.enabled(if: ProcessInfo.processInfo.environment["NOTE62_CASE_SENSITIVE_DIR"] != nil))
    func filesThatDifferOnlyInLetterCaseStayTwoNotes() async throws {
        let base = try #require(ProcessInfo.processInfo.environment["NOTE62_CASE_SENSITIVE_DIR"])
        let folder = URL(fileURLWithPath: base).appendingPathComponent("vault-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try "# Malé\n".write(to: folder.appendingPathComponent("a.md"), atomically: true, encoding: .utf8)
        try "# Velké\n".write(to: folder.appendingPathComponent("A.md"), atomically: true, encoding: .utf8)
        try Data([1]).write(to: folder.appendingPathComponent("i.png"))
        try Data([2]).write(to: folder.appendingPathComponent("I.png"))
        let vault = try Vault.open(at: folder)
        let index = try VaultIndex.open(vault: vault, directory: env.indexDirectory)
        let indexer = VaultIndexer(vault: vault, index: index)
        try await indexer.sync()
        #expect(try await index.notes().count == 2)
        try "# Malé změněné\n".write(to: folder.appendingPathComponent("a.md"), atomically: true, encoding: .utf8)
        try await indexer.apply([.changed("a.md"), .changed("i.png")])
        #expect(try await index.notes().map(\.path).sorted() == ["A.md", "a.md"])
        #expect(try await index.attachments().map(\.path).sorted() == ["I.png", "i.png"])
        try FileManager.default.removeItem(at: folder.appendingPathComponent("A.md"))
        try await indexer.apply([.changed("a.md")])
        #expect(try await index.notes().map(\.path) == ["a.md"])  // only when the other one is really gone
    }

    // MARK: Reading through VaultKit

    @Test func aLinkPutInPlaceOfANoteOrAFolderIsNotFollowed() throws {
        let outside = env.root.deletingLastPathComponent().appendingPathComponent("outside-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: outside) }
        try "# Tajné\n".write(to: outside.appendingPathComponent("secret.md"), atomically: true, encoding: .utf8)
        try FileManager.default.createSymbolicLink(
            atPath: env.path("a.md"), withDestinationPath: outside.appendingPathComponent("secret.md").path)
        try FileManager.default.createSymbolicLink(atPath: env.path("dir"), withDestinationPath: outside.path)

        // as if the files were regular a moment ago, when the scan listed them
        for path in ["a.md", "dir/secret.md"] {
            let item = VaultIndexer.DiskItem(path: path, isNote: true, size: 8, mtime: 1)
            let kind = try VaultIndexer.load(VaultIndexer.WorkItem(item: item, existingHash: nil), vault: env.vault)
            guard case .problem(_, let problem, _, _, _) = kind else {
                Issue.record("\(path) was read: \(kind)")
                continue
            }
            #expect(problem == .symbolicLink)
        }
    }

    @Test func theHashOfANoteIsTheSameWithAndWithoutABOM() throws {
        try env.writeData("a.md", Data([0xEF, 0xBB, 0xBF] + Array("# A\n".utf8)))
        try env.write("b.md", "# A\n")
        let item = { (path: String) in VaultIndexer.DiskItem(path: path, isNote: true, size: 1, mtime: 1) }
        let hashes = try ["a.md", "b.md"].map { path -> String in
            guard
                case .parsed(let note) = try VaultIndexer.load(
                    VaultIndexer.WorkItem(item: item(path), existingHash: nil), vault: env.vault)
            else { return "" }
            return note.hash
        }
        #expect(hashes[0] == hashes[1] && !hashes[0].isEmpty)
    }

    // MARK: A moved root

    @Test func aMovedVaultRootIsAnErrorAndErasesNothing() async throws {
        try env.write("Notes/a.md", "# A\n\n- [ ] Úkol\n")
        try env.write("b.md", "# B\n")
        try await indexer.sync()
        let before = try await index.dump()
        let moved = env.root.deletingLastPathComponent().appendingPathComponent("moved-\(UUID().uuidString)")
        try FileManager.default.moveItem(at: env.root, to: moved)
        defer { try? FileManager.default.moveItem(at: moved, to: env.root) }
        for changes in [[VaultChange.subtreeChanged("Notes")], [.changed("Notes/a.md")], [.rescan]] {
            await #expect(throws: VaultError.self) { try await indexer.apply(changes) }
        }
        await #expect(throws: VaultError.self) { try await indexer.sync() }
        #expect(try await index.dump() == before)
    }

    // MARK: Candidates of an interrupted run

    @Test func aProvisionalTaskThatWasEditedDoesNotTakeTheIdOfAMovedTask() async throws {
        try env.write("a.md", "# A\n")
        try env.write("b.md", "# B\n")
        try env.write("z.md", "# Z\n\n- [ ] Vyřídit pojistku @2026-12-18\n")
        try await indexer.sync()
        let source = try #require(await index.note(atPath: "z.md"))
        let original = try #require(await index.tasks(inNote: source.id).first).id

        // a cancelled run: the copy in a.md is indexed, the removal from z.md is not
        try env.write("a.md", "# A\n\n- [ ] Vyřídit pojistku @2026-12-18\n")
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
        // before the retry the user changes the task in a.md and pastes the original into b.md
        try env.write("a.md", "# A\n\n- [ ] Vyřídit pojistku jinak @2026-12-19\n")
        try env.write("b.md", "# B\n\n- [ ] Vyřídit pojistku @2026-12-18\n")
        try env.write("z.md", "# Z\n")
        try await indexer.sync()

        let b = try #require(await index.note(atPath: "b.md"))
        let a = try #require(await index.note(atPath: "a.md"))
        #expect(try await index.tasks(inNote: b.id).first?.id == original)
        #expect(try await index.tasks(inNote: a.id).first?.id != original)
        #expect(try await index.count("pending_tasks") == 0)
    }

    // MARK: A hint follows its task

    @Test func aDeferredHintFollowsTheTaskWhenTheDestinationIsEditedAgain() async throws {
        try env.write("z.md", "# S\n\n- [ ] Vyřídit pojistku @2026-12-18 !!\n")
        try env.write("a.md", "# D\n")
        try await indexer.sync()
        let source = try #require(await index.note(atPath: "z.md"))
        let moved = try #require(await index.tasks(inNote: source.id).first)

        await indexer.expect([TaskIdentityHint(notePath: "a.md", line: 2, taskID: moved.id)])
        try env.write("a.md", "# D\n\n- [ ] Vyřídit pojistku včas @2026-12-30\n")
        try await indexer.apply([.changed("a.md")])
        // the destination is edited before the source is processed: a task is inserted above
        try env.write("a.md", "# D\n\n- [ ] Cizí úkol\n- [ ] Vyřídit pojistku včas @2026-12-30\n")
        try await indexer.apply([.changed("a.md")])
        try env.write("z.md", "# S\n")
        try await indexer.apply([.changed("z.md")])

        let destination = try #require(await index.note(atPath: "a.md"))
        let tasks = try await index.tasks(inNote: destination.id)
        #expect(tasks.first { $0.task.text == "Vyřídit pojistku včas" }?.id == moved.id)
        #expect(tasks.first { $0.task.text == "Cizí úkol" }?.id != moved.id)
        #expect(try await index.count("pending_hints") == 0)
    }

    @Test func aDeferredHintIsDroppedWhenItsTaskIsEdited() async throws {
        try env.write("z.md", "# S\n\n- [ ] Vyřídit pojistku\n")
        try env.write("a.md", "# D\n")
        try await indexer.sync()
        let source = try #require(await index.note(atPath: "z.md"))
        let moved = try #require(await index.tasks(inNote: source.id).first)
        await indexer.expect([TaskIdentityHint(notePath: "a.md", line: 2, taskID: moved.id)])
        try env.write("a.md", "# D\n\n- [ ] Vyřídit pojistku včas\n")
        try await indexer.apply([.changed("a.md")])
        try env.write("a.md", "# D\n\n- [ ] Úplně jiný text\n")  // the hinted task is gone
        try await indexer.apply([.changed("a.md")])
        try env.write("z.md", "# S\n")
        try await indexer.apply([.changed("z.md")])
        let destination = try #require(await index.note(atPath: "a.md"))
        #expect(try await index.tasks(inNote: destination.id).map(\.id).contains(moved.id) == false)
        #expect(try await index.count("pending_hints") == 0)
    }

    // MARK: Folders written with a slash

    @Test(arguments: ["Notes", "Notes/", "/Notes", "//Notes//", "Notes//"])
    func foldersOfQueriesAreNormalized(folder: String) async throws {
        try env.write("Notes/a.md", "# Alfa kolo\n")
        try env.write("Notes/Pod/b.md", "# Beta kolo\n")
        try env.write("NotesX/c.md", "# Gama kolo\n")
        try env.write("d.md", "# Delta kolo\n")
        try await indexer.sync()
        #expect(try await index.notes(inFolder: folder).map(\.path) == ["Notes/Pod/b.md", "Notes/a.md"])
        #expect(
            try await index.search("kolo", folder: folder).map(\.note.path).sorted() == [
                "Notes/Pod/b.md", "Notes/a.md",
            ])
        for everything in ["", "/", "//"] {
            #expect(try await index.notes(inFolder: everything).count == 4)
            #expect(try await index.search("kolo", folder: everything).count == 4)
        }
    }

    // MARK: Links out of the vault

    @Test func linksOutOfTheVaultAreUnresolvedButLinksToTheNoteItselfAreNot() async throws {
        try env.write(
            "a.md", "# Nadpis\n\n[missing](../missing.md) [[../../x]] ![](../obr.png) [[#Nadpis]] [ok](#Nadpis)\n")
        try await indexer.sync()
        let unresolved = try await index.unresolvedLinks()
        #expect(Set(unresolved.map(\.link.target)) == ["../missing.md", "../../x", "../obr.png"])
        #expect(try await index.stats().unresolvedLinks == 3)
        let note = try #require(await index.note(atPath: "a.md"))
        let resolutions = try await index.links(fromNote: note.id).map(\.resolution)
        #expect(resolutions == [.unresolved, .unresolved, .unresolved, .note(note.id), .note(note.id)])
    }

    @Test func valuesOfMarkdownKitAndTasksKitAreStoredAsTheyAre() async throws {
        let text =
            "---\ntags: [Cafe\u{301}]\n---\n# Cafe\u{301} nadpis\n\n- [ ] U\u{301}kol cafe\u{301} #Cafe\u{301}\n"
            + "Text #Re\u{301}sume\u{301}\n"
        try await write("a.md", text)
        let note = try #require(await index.note(atPath: "a.md"))
        let document = MarkdownDocument(text)
        #expect(try await index.headings(ofNote: note.id).map(\.text) == document.headings.map(\.text))
        #expect(note.title == document.headings.first?.text)
        #expect(try await index.tasks(inNote: note.id).map(\.task.text) == TaskItem.parseAll(in: text).map(\.text))
        let keys = Set(document.tags.map(\.key) + (document.frontmatter?.tags ?? []).map { $0.lowercased() })
        #expect(Set(try await index.tags().map(\.tag)) == keys)
        // the text for searching is normalized: the NFC query finds it
        #expect(try await index.search("úkol").count == 1)
        #expect(try await index.search("café").count == 1)
    }
}
