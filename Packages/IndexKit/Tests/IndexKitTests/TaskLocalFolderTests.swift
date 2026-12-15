import Foundation
import TasksKit
import Testing
import VaultKit

@testable import IndexKit

/// Tasks of notes in a folder with the role "Tasks only in notes" (subfolders too) stay out of every overview like
/// `task_scope: local` (docs/07, "Lokální úkoly"), work in their notes, and a change of the role or a move of the
/// folder shows without reopening the index.
struct TaskLocalFolderTests {
    let env: TestVault
    let index: VaultIndex
    let indexer: VaultIndexer
    let context: TaskViewContext

    init() throws {
        env = try TestVault()
        index = try env.openIndex()
        indexer = VaultIndexer(vault: env.vault, index: index)
        context = TaskViewContext(today: try #require(TaskDate("2026-12-11")))
        try env.write("Notes/live.md", "- [ ] Živý úkol @2026-12-11 #zive\n")
        try env.write("Reviews/week.md", "- [ ] Revize @2026-12-11 #revize\n")
        try env.write("Reviews/Deep/older.md", "- [ ] Hluboká revize @2026-12-11 #revize\n")
        try env.write("Reviews2/other.md", "- [ ] Sousední @2026-12-11 #soused\n")
        try env.vault.setLocalTasks("Reviews", enabled: true)
    }

    private func today() async throws -> [String] {
        try await index.tasks(TaskQuery(view: .today), context: context).flatMap(\.tasks).map(\.task.text).sorted()
    }

    @Test func tasksOfTheFolderAndItsSubfoldersAreNotInViewsCountsTagsOrExports() async throws {
        try await indexer.sync()
        #expect(try await today() == ["Sousední", "Živý úkol"])
        #expect(try await index.taskCounts(context: context).today == 2)
        #expect(try await index.taskCounts(context: context).byArea == 2)
        #expect(try await index.taskTagCounts().map(\.name).sorted() == ["soused", "zive"])
        #expect(try await index.allTasks().map(\.task.text).sorted() == ["Sousední", "Živý úkol"])
        let all = try await index.evaluate(TaskQuery(view: .today), context: context, prefilter: false)
        #expect(all.flatMap(\.tasks).count == 2)
    }

    @Test func aViewThatNamesTheFolderGetsNothingAndTasksWorkInTheNote() async throws {
        try await indexer.sync()
        var query = TaskQuery(view: .today)
        query.folder = "Reviews/Deep"
        #expect(try await index.tasks(query, context: context).flatMap(\.tasks).isEmpty)
        let note = try #require(try await index.note(atPath: "Reviews/Deep/older.md"))
        let own = try await index.tasks(inNote: note.id)
        #expect(own.map(\.task.text) == ["Hluboká revize"])
        #expect(try await index.task(id: own[0].id) != nil)
    }

    @Test func turningTheRoleOffAndOnShowsWithoutReopeningTheIndex() async throws {
        try await indexer.sync()
        #expect(try await index.taskCounts(context: context).today == 2)
        try env.vault.setLocalTasks("Reviews", enabled: false)
        #expect(try await index.taskCounts(context: context).today == 4)
        try env.vault.setLocalTasks("Reviews/Deep", enabled: true)
        #expect(try await today() == ["Revize", "Sousední", "Živý úkol"])
        try env.vault.setLocalTasks("Reviews", enabled: true)
        #expect(try await index.taskCounts(context: context).today == 2)
    }

    @Test func movingTheFolderKeepsItsTasksOutOfTheOverviews() async throws {
        try await indexer.sync()
        try env.vault.move(from: "Reviews", to: "Archive2/Revize")
        try await indexer.sync()
        #expect(env.vault.localTaskFolders == ["Archive2/Revize"])
        #expect(try await today() == ["Sousední", "Živý úkol"])
        #expect(try await index.taskCounts(context: context).today == 2)
        // Back out of the role folder: the notes are ordinary again.
        try env.vault.move(from: "Archive2/Revize/week.md", to: "Notes/week.md")
        try await indexer.sync()
        #expect(try await today() == ["Revize", "Sousední", "Živý úkol"])
    }

    @Test func aNoteMovedIntoTheFolderLeavesTheOverviews() async throws {
        try await indexer.sync()
        try env.vault.move(from: "Notes/live.md", to: "Reviews/live.md")
        try await indexer.sync()
        #expect(try await today() == ["Sousední"])
    }
}
