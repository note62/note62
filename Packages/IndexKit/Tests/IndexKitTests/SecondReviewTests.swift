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
