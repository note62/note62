import Foundation
import TasksKit
import Testing
import VaultKit

@testable import IndexKit

/// Tasks of a note with `task_scope: local` stay out of every overview (docs/07, "Lokální úkoly") and work in the
/// note itself; a change of the property shows after the note is indexed again.
struct TaskLocalScopeTests {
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
        try env.write("Notes/review.md", "---\ntask_scope: local\n---\n- [ ] Lokální úkol @2026-12-11 #lokalni\n")
    }

    private func today() async throws -> [String] {
        try await index.tasks(TaskQuery(view: .today), context: context).flatMap(\.tasks).map(\.task.text).sorted()
    }

    @Test func localTasksAreNotInViewsCountsTagsOrExports() async throws {
        try await indexer.sync()
        #expect(try await today() == ["Živý úkol"])
        #expect(try await index.taskCounts(context: context).today == 1)
        #expect(try await index.taskCounts(context: context).byArea == 1)
        #expect(try await index.taskCounts(context: context).dueTimesToday.isEmpty)
        #expect(try await index.taskTagCounts().map(\.name) == ["zive"])
        #expect(try await index.allTasks().map(\.task.text) == ["Živý úkol"])
        let all = try await index.evaluate(TaskQuery(view: .today), context: context, prefilter: false)
        #expect(all.flatMap(\.tasks).count == 1)
    }

    @Test func localTasksWorkInTheirNote() async throws {
        try await indexer.sync()
        let note = try #require(try await index.note(atPath: "Notes/review.md"))
        let own = try await index.tasks(inNote: note.id)
        #expect(own.map(\.task.text) == ["Lokální úkol"])
        #expect(try await index.task(id: own[0].id) != nil)
    }

    @Test func valueIsReadWithoutRegardToCaseAndOtherTypesAreIgnored() async throws {
        try env.write("Notes/upper.md", "---\ntask_scope: LOCAL\n---\n- [ ] Velká písmena @2026-12-11\n")
        try env.write("Notes/quoted.md", "---\ntask_scope: \" Local \"\n---\n- [ ] Uvozovky @2026-12-11\n")
        try env.write("Notes/other.md", "---\ntask_scope: global\n---\n- [ ] Jiná hodnota @2026-12-11\n")
        try env.write("Notes/list.md", "---\ntask_scope: [local]\n---\n- [ ] Seznam @2026-12-11\n")
        try env.write("Notes/number.md", "---\ntask_scope: 1\n---\n- [ ] Číslo @2026-12-11\n")
        try await indexer.sync()
        #expect(try await today() == ["Jiná hodnota", "Číslo", "Seznam", "Živý úkol"].sorted())
    }

    @Test func removingThePropertyBringsTheTasksBack() async throws {
        try await indexer.sync()
        #expect(try await index.taskCounts(context: context).today == 1)
        try env.write("Notes/review.md", "---\ntitle: Revize\n---\n- [ ] Lokální úkol @2026-12-11 #lokalni\n")
        try await indexer.sync()
        #expect(try await today() == ["Lokální úkol", "Živý úkol"])
        #expect(try await index.taskCounts(context: context).today == 2)
        try env.write("Notes/review.md", "---\ntask_scope: local\n---\n- [ ] Lokální úkol @2026-12-11 #lokalni\n")
        try await indexer.sync()
        #expect(try await today() == ["Živý úkol"])
    }
}
