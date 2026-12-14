import Foundation
import TasksKit
import Testing
import VaultKit

@testable import IndexKit

/// Identity of tasks (docs/07, "Identita úkolu").
struct TaskIdentityTests {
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

    private func tasks(_ path: String) async throws -> [IndexedTask] {
        let note = try #require(await index.note(atPath: path))
        return try await index.tasks(inNote: note.id)
    }

    private func id(_ path: String, containing text: String) async throws -> String {
        try #require(await tasks(path).first { $0.task.text.contains(text) }).id
    }

    @Test func allTasksListsEveryStateInNoteOrder() async throws {
        try await write("b.md", "- [x] Hotovo\n- [ ] Otevřeno\n")
        try await write("a.md", "- [-] Zrušeno\n")
        let all = try await index.allTasks()
        #expect(all.map(\.notePath) == ["a.md", "b.md", "b.md"])
        #expect(all.map(\.task.text) == ["Zrušeno", "Hotovo", "Otevřeno"])
    }

    @Test func sameTextGivesDifferentIdentities() async throws {
        try await write("a.md", "- [ ] Zkontrolovat poštu\n- [ ] Zkontrolovat poštu\n")
        let ids = try await tasks("a.md").map(\.id)
        #expect(ids.count == 2)
        #expect(Set(ids).count == 2)
        // they stay when the file is saved again
        try await write("a.md", "# Nadpis\n\n- [ ] Zkontrolovat poštu\n- [ ] Zkontrolovat poštu\n")
        #expect(try await tasks("a.md").map(\.id) == ids)
    }

    @Test func changingTheDueDateKeepsTheIdentity() async throws {
        try await write("a.md", "- [ ] Zálohovat fotografie @2026-12-12\n- [ ] Zálohovat fotografie @2026-12-19\n")
        let ids = try await tasks("a.md").map(\.id)
        try await write("a.md", "- [ ] Zálohovat fotografie @2026-12-12 !!\n- [ ] Zálohovat fotografie @2026-12-26\n")
        let after = try await tasks("a.md")
        #expect(after.map(\.id) == ids)
        // state, priority and due date at once
        try await write(
            "a.md",
            "- [x] Zálohovat fotografie @2026-12-12 !! done:2026-12-12\n- [ ] Zálohovat fotografie @2026-12-26\n")
        #expect(try await tasks("a.md").map(\.id) == ids)
    }

    @Test func movingTheLineKeepsTheIdentity() async throws {
        try await write("a.md", "- [ ] Jedna @2026-12-12\n- [ ] Dva @2026-12-13\n- [ ] Tři\n")
        let ids = try await tasks("a.md").map(\.id)
        try await write(
            "a.md", "# Nový nadpis\n\nText navíc\n\n- [ ] Jedna @2026-12-12\n- [ ] Dva @2026-12-13\n- [ ] Tři\n")
        #expect(try await tasks("a.md").map(\.id) == ids)
        // reordering: the text decides, not the position
        try await write("a.md", "- [ ] Tři\n- [ ] Dva @2026-12-13\n- [ ] Jedna @2026-12-12\n")
        #expect(try await tasks("a.md").map(\.id) == ids.reversed())
    }

    @Test func editingTheTextAtTheSamePositionKeepsTheIdentity() async throws {
        try await write("a.md", "- [ ] Koupit mléko @2026-12-11\n- [ ] Zavolat do servisu\n")
        let ids = try await tasks("a.md").map(\.id)
        try await write("a.md", "- [ ] Koupit ovesné mléko a chleba @2026-12-11\n- [ ] Zavolat do servisu\n")
        #expect(try await tasks("a.md").map(\.id) == ids)
        // an unrelated text at the same position is a new task
        try await write("a.md", "- [ ] Úplně jiná věc\n- [ ] Zavolat do servisu\n")
        let after = try await tasks("a.md").map(\.id)
        #expect(after[0] != ids[0])
        #expect(after[1] == ids[1])
    }

    @Test func editingTheTextAndInsertingAboveKeepsTheIdentity() async throws {
        try await write("a.md", "- [ ] Koupit mléko\n")
        let ids = try await tasks("a.md").map(\.id)
        try await write("a.md", "Úvod\n\nDalší odstavec\n\n- [ ] Koupit ovesné mléko\n")
        #expect(try await tasks("a.md").map(\.id) == ids)
    }

    @Test func blockIDIsTheIdentityTogetherWithTheNoteID() async throws {
        try await write("a.md", "- [ ] Objednat pláště ^plaste\n- [ ] Úkol ^shrnuti\n")
        try await write("b.md", "- [ ] Úplně jiný text ^shrnuti\n")
        let a = try #require(await index.note(atPath: "a.md"))
        let b = try #require(await index.note(atPath: "b.md"))
        let inA = try await tasks("a.md")
        #expect(inA[0].id == "\(a.id.uuidString.lowercased())^plaste")
        let shared = try await tasks("b.md")
        #expect(shared[0].id == "\(b.id.uuidString.lowercased())^shrnuti")
        #expect(shared[0].id != inA[1].id)
        // the text may change, the identity is the block ID
        try await write("a.md", "- [ ] Zcela jiný text ^plaste\n")
        #expect(try await tasks("a.md")[0].id == inA[0].id)
        #expect(try await index.task(id: inA[0].id)?.task.text == "Zcela jiný text")
    }

    @Test func movingTheNoteKeepsTheIdentityOfTasksAndNote() async throws {
        try await write("a.md", "- [ ] Zavolat @2026-12-11\n- [ ] Zavolat\n- [ ] Blok ^b1\n")
        let note = try #require(await index.note(atPath: "a.md"))
        let ids = try await tasks("a.md").map(\.id)
        try env.move("a.md", "Sloučené/jinak.md")
        try await indexer.apply([.changed("a.md"), .changed("Sloučené/jinak.md")])
        let moved = try #require(await index.note(atPath: "Sloučené/jinak.md"))
        #expect(moved.id == note.id)
        #expect(try await tasks("Sloučené/jinak.md").map(\.id) == ids)
        #expect(try await index.note(atPath: "a.md") == nil)
    }

    @Test func movingTheNoteSeenInTwoSeparateRunsKeepsTheIdentity() async throws {
        try await write("a.md", "- [ ] Zavolat @2026-12-11\n- [ ] Zavolat\n")
        let note = try #require(await index.note(atPath: "a.md"))
        let ids = try await tasks("a.md").map(\.id)
        try env.move("a.md", "b.md")
        try await indexer.apply([.changed("a.md")])  // the removal arrives first
        try await indexer.apply([.changed("b.md")])
        let moved = try #require(await index.note(atPath: "b.md"))
        #expect(moved.id == note.id)
        #expect(try await tasks("b.md").map(\.id) == ids)
    }

    @Test func aNoteMovedByTheAppKeepsTheIdentityEvenWhenItsContentChanged() async throws {
        try await write("a.md", "- [ ] Zavolat\n")
        let note = try #require(await index.note(atPath: "a.md"))
        try env.move("a.md", "Složka/b.md")
        try env.write("Složka/b.md", "# Úplně jiný obsah\n\n- [ ] Zavolat\n")
        let report = try await indexer.recordMove(from: "a.md", to: "Složka/b.md")
        #expect(report.moved == 1)
        #expect(try await index.note(atPath: "Složka/b.md")?.id == note.id)
    }

    @Test func movingAFolderKeepsAllIdentities() async throws {
        try await write("Projekt/a.md", "# A\n\n- [ ] Úkol A\n")
        try await write("Projekt/Pod/b.md", "# B\n\n- [ ] Úkol B\n")
        let a = try #require(await index.note(atPath: "Projekt/a.md"))
        let b = try #require(await index.note(atPath: "Projekt/Pod/b.md"))
        let taskA = try await id("Projekt/a.md", containing: "Úkol A")
        try env.move("Projekt", "Archiv/Projekt")
        let report = try await indexer.apply([.subtreeChanged("Projekt"), .subtreeChanged("Archiv/Projekt")])
        #expect(report.moved == 2)
        #expect(try await index.note(atPath: "Archiv/Projekt/a.md")?.id == a.id)
        #expect(try await index.note(atPath: "Archiv/Projekt/Pod/b.md")?.id == b.id)
        #expect(try await id("Archiv/Projekt/a.md", containing: "Úkol A") == taskA)
        #expect(try await index.stats().notes == 2)
    }

    @Test func aTaskCutAndPastedIntoAnotherNoteKeepsItsIdentity() async throws {
        try await write("a.md", "- [ ] Vyřídit pojistku @2026-12-18 !!\n- [ ] Zůstává\n")
        try await write("b.md", "# B\n")
        let moved = try await id("a.md", containing: "pojistku")
        // in one run
        try env.write("a.md", "- [ ] Zůstává\n")
        try env.write("b.md", "# B\n\n- [ ] Vyřídit pojistku @2026-12-18 !!\n")
        try await indexer.apply([.changed("a.md"), .changed("b.md")])
        #expect(try await id("b.md", containing: "pojistku") == moved)
        // and back in two runs
        try await write("b.md", "# B\n")
        try await write("a.md", "- [ ] Zůstává\n- [ ] Vyřídit pojistku @2026-12-18 !!\n")
        #expect(try await id("a.md", containing: "pojistku") == moved)
    }

    @Test func aRecurringTaskCompletedElsewhereKeepsTheIdentityOnTheDoneLine() async throws {
        try await write("a.md", "- [ ] Vynést bioodpad @2026-12-17 every week\n- [ ] Jiný @2026-12-17 every week\n")
        let original = try await id("a.md", containing: "bioodpad")
        let other = try await id("a.md", containing: "Jiný")
        // synchronized: the open occurrence with a later date above the done one
        try await write(
            "a.md",
            """
            - [ ] Vynést bioodpad @2026-12-24 every week
            - [x] Vynést bioodpad @2026-12-17 every week done:2026-12-17
            - [ ] Jiný @2026-12-17 every week

            """)
        let after = try await tasks("a.md")
        let done = try #require(after.first { $0.task.state == .done })
        let reopened = try #require(after.first { $0.task.text.contains("bioodpad") && $0.task.state == .open })
        #expect(done.id == original)
        #expect(reopened.id != original)
        #expect(after.first { $0.task.text == "Jiný" }?.id == other)
    }

    @Test func aPostponedRecurringTaskCompletedElsewhereKeepsTheIdentityOnTheDoneLine() async throws {
        try await write("a.md", "- [~] Vynést bioodpad @2026-12-17 every week\n")
        let original = try await id("a.md", containing: "bioodpad")
        try await write(
            "a.md",
            """
            - [ ] Vynést bioodpad @2026-12-24 every week
            - [x] Vynést bioodpad @2026-12-17 every week done:2026-12-17

            """)
        let after = try await tasks("a.md")
        let done = try #require(after.first { $0.task.state == .done })
        let reopened = try #require(after.first { $0.task.state == .open })
        #expect(done.id == original)
        #expect(reopened.id != original)
    }

    @Test func reopeningACompletedRecurringTaskKeepsTheIdentityOfTheOriginal() async throws {
        try await write("a.md", "- [ ] Vynést bioodpad @2026-12-17 every week\n- [ ] Jiný @2026-12-17 every week\n")
        let original = try await id("a.md", containing: "bioodpad")
        let other = try await id("a.md", containing: "Jiný")
        try await write(
            "a.md",
            """
            - [ ] Vynést bioodpad @2026-12-24 every week
            - [x] Vynést bioodpad @2026-12-17 every week done:2026-12-17
            - [ ] Jiný @2026-12-17 every week

            """)
        // reopened: the done line is open again and the occurrence that its completion inserted is gone
        try await write("a.md", "- [ ] Vynést bioodpad @2026-12-17 every week\n- [ ] Jiný @2026-12-17 every week\n")
        let after = try await tasks("a.md")
        #expect(after.count == 2)
        #expect(after.first { $0.task.text.contains("bioodpad") }?.id == original)
        #expect(after.first { $0.task.text == "Jiný" }?.id == other)
    }

    @Test func reopeningDoesNotTakeTheIdOfAnUnchangedLookalike() async throws {
        let before =
            "- [ ] a @2026-12-11 every week !!\n- [ ] a @2026-12-18 every week\n- [x] a @2026-12-11 every week done:2026-12-11\n"
        try await write("a.md", before)
        let ids = try await tasks("a.md").map(\.id)
        try await write("a.md", "- [ ] a @2026-12-11 every week !!\n- [ ] a @2026-12-11 every week\n")
        let after = try await tasks("a.md").map(\.id)
        #expect(after.first == ids[0])
        #expect(after.last == ids[2])
    }

    @Test func reopeningKeepsTheIdOfTheOriginalWhenAnIdenticalTaskExists() async throws {
        let before =
            "- [ ] a @2026-12-11 every week\n- [ ] a @2026-12-18 every week\n- [x] a @2026-12-11 every week done:2026-12-11\n"
        try await write("a.md", before)
        let ids = try await tasks("a.md").map(\.id)
        try await write("a.md", "- [ ] a @2026-12-11 every week\n- [ ] a @2026-12-11 every week\n")
        let after = try await tasks("a.md").map(\.id)
        #expect(after == [ids[0], ids[2]])
    }

    @Test func completingNextToAnExistingOccurrenceKeepsBothIds() async throws {
        try await write("a.md", "- [ ] a @2026-12-18 every week\n- [ ] a @2026-12-11 every week\n")
        let ids = try await tasks("a.md").map(\.id)
        // the completion found its next occurrence on the line above and inserted none
        try await write("a.md", "- [ ] a @2026-12-18 every week\n- [x] a @2026-12-11 every week done:2026-12-11\n")
        #expect(try await tasks("a.md").map(\.id) == ids)
    }

    @Test func reopeningACompletedTaskWithoutADoneDateKeepsTheId() async throws {
        try await write("a.md", "- [ ] a @2026-12-18 every week\n- [x] a @2026-12-11 every week\n")
        let ids = try await tasks("a.md").map(\.id)
        try await write("a.md", "- [ ] a @2026-12-11 every week\n")
        #expect(try await tasks("a.md").map(\.id) == [ids[1]])
    }

    @Test func editingTheTextOfAReopenedRecurringTaskKeepsItsId() async throws {
        try await write(
            "a.md",
            "- [ ] Vynést bioodpad @2026-12-24 every week\n- [x] Vynést bioodpad @2026-12-17 every week done:2026-12-17\n"
        )
        let ids = try await tasks("a.md").map(\.id)
        try await write("a.md", "- [ ] Vynést bioodpad @2026-12-17 every week\n")
        try await write("a.md", "- [ ] Vynést bioodpad a papír @2026-12-17 every week\n")
        #expect(try await tasks("a.md").map(\.id) == [ids[1]])
    }

    /// Identical recurring lines, with or without the next occurrence above them: completing any of them and
    /// reopening it again never moves an id from an unchanged line to another one.
    @Test(arguments: [2, 3], [0, 1, 2, 3, 4, 5])
    func identicalLinesKeepTheirIds(count: Int, variant: Int) async throws {
        // variants 0...2: the completed copy, without an occurrence above; 3...5: with it
        let occurrenceAbove = variant >= 3
        let which = variant % 3
        guard which < count else { return }
        let next = "- [ ] a @2026-12-18 every week"
        let same = "- [ ] a @2026-12-11 every week"
        let original =
            ((occurrenceAbove ? [next] : []) + Array(repeating: same, count: count)).joined(separator: "\n") + "\n"
        try await write("a.md", original)
        let ids = try await tasks("a.md").map(\.id)
        let line = (occurrenceAbove ? 1 : 0) + which
        let today = try #require(TaskDate("2026-12-11"))
        let completed = try #require(TaskItem.completeRecurring(in: original, line: line, today: today))
        try await write("a.md", completed.text)
        let after = try await tasks("a.md")
        var expected = ids
        let doneLine = completed.completedLine
        // only the first copy has the existing occurrence right above it; the others get an inserted one
        let inserts = !(occurrenceAbove && which == 0)
        if inserts {
            // the inserted occurrence is a new task above the done one, the others keep their ids
            #expect(!ids.contains(after[completed.openLine].id))
            expected.insert(after[completed.openLine].id, at: completed.openLine)
        }
        #expect(after.map(\.id) == expected)
        #expect(after[doneLine].task.state == .done)
        // The undo cannot tell a reused neighbour from an inserted one, so that one goes with it (docs/07).
        guard inserts else { return }
        // The undo cannot tell a reused neighbour from an inserted one, so that one goes with it (docs/07).
        guard inserts else { return }
        let reopened = try #require(
            TaskItem.reopenRecurring(in: completed.text, line: doneLine, to: .open, today: today))
        #expect(reopened == original)
        try await write("a.md", reopened)
        #expect(try await tasks("a.md").map(\.id) == ids)
    }

    @Test func aRecurringTaskThatJustChangedItsDateIsNotTakenForACompletion() async throws {
        try await write("a.md", "- [ ] Vynést bioodpad @2026-12-17 every week\n")
        let original = try await id("a.md", containing: "bioodpad")
        try await write("a.md", "- [ ] Vynést bioodpad @2026-12-31 every week\n")
        #expect(try await tasks("a.md").map(\.id) == [original])
    }

    @Test func hintsFromTheAppAreTaken() async throws {
        try await write("a.md", "- [ ] Alfa\n")
        let original = try await id("a.md", containing: "Alfa")
        await indexer.expect([TaskIdentityHint(notePath: "a.md", line: 2, taskID: original)])
        try await write("a.md", "- [ ] Beta\n\n- [ ] Zcela jiný text\n")
        #expect(try await tasks("a.md").first { $0.line == 2 }?.id == original)
    }

    @Test func hintsCannotStealAnIdOfAnotherNote() async throws {
        try await write("a.md", "- [ ] Alfa\n")
        let alfa = try await id("a.md", containing: "Alfa")
        await indexer.expect([TaskIdentityHint(notePath: "b.md", line: 0, taskID: alfa)])
        try await write("b.md", "- [ ] Beta\n")
        #expect(try await id("b.md", containing: "Beta") != alfa)
        #expect(try await tasks("a.md").map(\.id) == [alfa])
    }

    @Test func eraseGivesNewIdentities() async throws {
        try await write("a.md", "- [ ] Alfa\n")
        let before = try await id("a.md", containing: "Alfa")
        try await index.erase()
        try await indexer.sync()
        #expect(try await id("a.md", containing: "Alfa") != before)
    }

    // MARK: Fixture

    @Test func sampleVaultIdentities() async throws {
        let sample = try TestVault(copying: TestVault.sampleVault)
        let sampleIndex = try sample.openIndex()
        let sampleIndexer = VaultIndexer(vault: sample.vault, index: sampleIndex)
        try await sampleIndexer.sync()
        let note = try #require(await sampleIndex.note(atPath: "tasks/Identita.md"))
        let other = try #require(await sampleIndex.note(atPath: "tasks/Identita druha.md"))
        let list = try await sampleIndex.tasks(inNote: note.id)
        let mail = list.filter { $0.task.text == "Zkontrolovat poštu" }
        #expect(mail.count == 2)
        #expect(mail[0].id != mail[1].id)
        let shared = try #require(list.first { $0.task.blockID == "shrnuti" })
        let sharedOther = try #require(
            try await sampleIndex.tasks(inNote: other.id).first { $0.task.blockID == "shrnuti" })
        #expect(shared.id != sharedOther.id)
        #expect(shared.id.hasSuffix("^shrnuti"))
        // the recurring pattern of the fixture is two lines
        let recurrence = try #require(await sampleIndex.note(atPath: "tasks/Opakovani.md"))
        let weekly = try await sampleIndex.tasks(inNote: recurrence.id).filter {
            $0.task.text.hasPrefix("Vynést bioodpad")
        }
        #expect(weekly.count == 2)
        #expect(weekly[0].id != weekly[1].id)
    }

    // MARK: The matcher

    @Test func matcherPairsEqualTasksInFileOrder() {
        let old = (0..<3).map { StoredTask(id: "id\($0)", columns: column("A"), line: $0) }
        let new = [column("A"), column("A")]
        let result = TaskIdentityMatcher.assign(noteID: "n", old: old, new: new, lines: [0, 1])
        #expect(result == ["id0", "id1"])
    }

    @Test func similarity() {
        #expect(TaskIdentityMatcher.similar("Koupit mléko", "Koupit ovesné mléko a chleba"))
        #expect(!TaskIdentityMatcher.similar("Koupit mléko", "Zavolat do servisu"))
        #expect(!TaskIdentityMatcher.similar("", "Něco"))
        #expect(TaskIdentityMatcher.similar("", ""))
    }

    private func column(_ text: String) -> TaskColumns {
        TaskColumns(
            status: " ", text: text, due: nil, priority: nil, recurrence: nil, doneDate: nil, tags: [], blockID: nil)
    }
}
