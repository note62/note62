import Foundation
import TasksKit
import Testing
import VaultKit

@testable import IndexKit

/// Identity of the recurrence forms of #1031 completed or reopened on another device (docs/07, "Identita úkolu").
struct TaskIdentityRecurrenceFormsTests {
    let env: TestVault
    let index: VaultIndex
    let indexer: VaultIndexer

    init() throws {
        env = try TestVault()
        index = try env.openIndex()
        indexer = VaultIndexer(vault: env.vault, index: index)
    }

    private func write(_ text: String) async throws {
        try env.write("a.md", text)
        try await indexer.apply([.changed("a.md")])
    }

    private func ids() async throws -> [String] {
        let note = try #require(await index.note(atPath: "a.md"))
        return try await index.tasks(inNote: note.id).map(\.id)
    }

    /// What completing the first line on `today` writes, as another device would.
    private func completed(_ line: String, today: String) throws -> String {
        try #require(TaskItem.completeRecurring(in: line + "\n", line: 0, today: TaskDate(today)!)).text
    }

    @Test(arguments: [
        "- [ ] pill @2026-12-21 every week 3x",
        "- [ ] run @2026-12-21 every 2 weeks on mon,thu",
        "- [ ] standup @2026-12-21 every weekday until 2027-06-30",
        "- [ ] filter @2026-10-01 every 3 months after done",
        "- [ ] pill @2026-12-21 every weekday after done 10x",
    ])
    func aCompletionElsewhereKeepsTheIdentityOnTheDoneLine(line: String) async throws {
        try await write(line + "\n- [ ] other\n")
        let before = try await ids()
        let after = try completed(line, today: "2026-12-21")
        try await write(after + "- [ ] other\n")
        let now = try await ids()
        #expect(now.count == 3)
        #expect(now[1] == before[0])  // the done line
        #expect(now[0] != before[0])  // the new occurrence
        #expect(now[2] == before[1])
    }

    @Test(arguments: [
        "- [ ] pill @2026-12-21 every week 3x",
        "- [ ] pill @2026-12-21 every weekday after done 10x",
        "- [ ] run @2026-12-21 every 2 weeks on mon,thu",
    ])
    func reopeningElsewhereKeepsTheIdentityOfTheOriginal(line: String) async throws {
        try await write(line + "\n")
        let original = try #require(await ids().first)
        let done = try completed(line, today: "2026-12-21")
        try await write(done)
        // reopened: the done line is open again and its occurrence (with the higher count) is gone
        try await write(line + "\n")
        #expect(try await ids() == [original])
    }

    @Test func afterDoneCompletedEarlyWithTheSameDueDateKeepsTheIdentity() async throws {
        // completed a month early: the next occurrence has the due date of the completed one
        let line = "- [ ] Filtr @2027-01-21 every month after done"
        try await write(line + "\n")
        let original = try #require(await ids().first)
        let done = try completed(line, today: "2026-12-21")
        #expect(done == line + "\n- [x] Filtr @2027-01-21 every month after done done:2026-12-21\n")
        try await write(done)
        let now = try await ids()
        #expect(now.count == 2)
        #expect(now[1] == original)
        #expect(now[0] != original)
        // reopened elsewhere: one open line again, with the original identity
        try await write(line + "\n")
        #expect(try await ids() == [original])
    }

    @Test func reopeningASameDateAfterDoneCompletionThatKeepsItsOccurrenceKeepsBothIdentities() async throws {
        let line = "- [ ] Filtr @2027-01-21 every month after done"
        try await write(line + "\n")
        try await write(try completed(line, today: "2026-12-21"))
        let before = try await ids()
        // only the done line reopened elsewhere: the occurrence above it stays
        try await write(line + "\n" + line + "\n")
        #expect(try await ids() == before)
    }

    @Test func anEndedAfterDoneSeriesKeepsTheIdentityOfAnUnchangedDuplicate() async throws {
        let line = "- [ ] pill @2026-12-21 every month after done 1x"
        try await write(line + "\n" + line + "\n")
        let before = try await ids()
        // the second one completed elsewhere: the series ends, no occurrence is inserted
        #expect(TaskItem.completeRecurring(in: line + "\n", line: 0, today: TaskDate("2026-12-21")!) == nil)
        let done = "- [x] pill @2026-12-21 every month after done 1x done:2026-12-21\n"
        try await write(line + "\n" + done)
        #expect(try await ids() == before)
    }
}
