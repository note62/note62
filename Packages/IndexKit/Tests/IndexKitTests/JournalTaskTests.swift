import Foundation
import TasksKit
import Testing
import VaultKit

@testable import IndexKit

/// Tasks of the entries of a journal stay out of every overview and work in their entry (ADR 0015).
struct JournalTaskTests {
    let env: TestVault
    let index: VaultIndex
    let indexer: VaultIndexer
    let context: TaskViewContext
    var store: JournalStore { JournalStore(vault: env.vault) }

    init() throws {
        env = try TestVault()
        index = try env.openIndex()
        indexer = VaultIndexer(vault: env.vault, index: index)
        context = TaskViewContext(today: try #require(TaskDate("2026-12-11")))
        try env.write("Notes/live.md", "- [ ] Live @2026-12-11 #live\n")
        try env.write("Trip/2026-12-11.md", "- [ ] Entry @2026-12-11 #entry\n")
        try env.write("Trip/2026/2026-12-10.md", "- [ ] Older @2026-12-11 #entry\n")
        try env.write("Trip2/other.md", "- [ ] Neighbor @2026-12-11 #neighbor\n")
        try env.write("Trip/Reading.md", "---\nhabit: daily\n---\n# Reading\n")
        try env.write("Notes/Running.md", "---\nhabit: daily\n---\n# Running\n")
        try store.create(JournalSettings(path: "Trip"), forbidding: [])
    }

    private func today(folder: String? = nil) async throws -> [String] {
        var query = TaskQuery(view: .today)
        query.folder = folder
        return try await index.tasks(query, context: context).flatMap(\.tasks).map(\.task.text).sorted()
    }

    @Test func tasksOfAJournalAreInNoViewCountTagOrExport() async throws {
        try await indexer.sync()
        #expect(try await today() == ["Live", "Neighbor"])
        #expect(try await index.taskCounts(context: context).today == 2)
        #expect(try await index.taskTagCounts().map(\.name).sorted() == ["live", "neighbor"])
        #expect(try await index.allTasks().map(\.task.text).sorted() == ["Live", "Neighbor"])
        #expect(try await index.overviewNoteIDs().count == 3)
    }

    @Test func aViewThatNamesTheJournalGetsNothingAndTheEntryKeepsItsTasks() async throws {
        try await indexer.sync()
        #expect(try await today(folder: "Trip").isEmpty)
        #expect(try await today(folder: "Trip/2026").isEmpty)
        let entry = try #require(try await index.note(atPath: "Trip/2026-12-11.md"))
        #expect(!(try await index.overviewNoteIDs(folder: "Trip").contains(entry.id)))
        #expect(try await index.tasks(inNote: entry.id).map(\.task.text) == ["Entry"])
    }

    @Test func aNoteOfAJournalIsNoHabit() async throws {
        try await indexer.sync()
        #expect(try await index.habitPaths() == ["Notes/Running.md"])
    }

    /// The switch for agents has nothing to do with the tasks.
    @Test func aJournalOpenToAgentsStaysOutToo() async throws {
        try await indexer.sync()
        try store.save(JournalSettings(path: "Trip", agents: true))
        #expect(try await today() == ["Live", "Neighbor"])
    }

    @Test func aChangeOfTheMarksShowsWithoutReopeningTheIndex() async throws {
        try await indexer.sync()
        try store.remove("Trip")
        #expect(try await today() == ["Entry", "Live", "Neighbor", "Older"])
        try store.create(JournalSettings(path: "Trip2"), forbidding: [])
        #expect(try await today() == ["Entry", "Live", "Older"])
    }

    @Test func aDamagedMarkDoesNotLetTheTasksOut() async throws {
        try await indexer.sync()
        #expect(try await today() == ["Live", "Neighbor"])
        try env.write(".note62/journals/\(JournalStore.identifier(for: "Trip")).json", "damaged")
        #expect(try await today() == ["Live", "Neighbor"])
    }

    @Test func theFilterOfTheTableCountsLeavesOutJournalsAndTemplates() throws {
        let leavesOut = index.tasksLeftOutFilter()
        #expect(leavesOut("Trip/2026-12-11.md"))
        #expect(leavesOut("Trip/2026/2026-12-10.md"))
        #expect(leavesOut("Templates/a.md"))
        #expect(!leavesOut("Trip2/other.md"))
        #expect(!leavesOut("Notes/live.md"))
    }
}
