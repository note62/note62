import Foundation
import GRDB
import TasksKit
import Testing
import VaultKit

@testable import IndexKit

/// Tasks of notes in the archive (role Archive, subfolders too) and in the trash stay out of every overview
/// (docs/07, "Archiv a koš"), and a change of the role shows without reopening the index.
struct TaskOverviewScopeTests {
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
        try env.write("Archive/old.md", "- [ ] Archivní úkol @2026-12-11 #arch\n")
        try env.write("Archive/Deep/older.md", "- [ ] Hluboký archivní úkol @2026-12-11 #arch\n")
        try env.vault.setFolderRole(.archive, to: "Archive")
    }

    private func today() async throws -> [String] {
        try await index.tasks(TaskQuery(view: .today), context: context).flatMap(\.tasks).map(\.task.text).sorted()
    }

    @Test func archiveTasksAreNotInViewsCountsTagsOrExports() async throws {
        try await indexer.sync()
        #expect(try await today() == ["Živý úkol"])
        #expect(try await index.taskCounts(context: context).today == 1)
        #expect(try await index.taskCounts(context: context).byArea == 1)
        #expect(try await index.taskCounts(context: context).dueTimesToday.isEmpty)
        #expect(try await index.taskTagCounts().map(\.name) == ["zive"])
        #expect(try await index.allTasks().map(\.task.text) == ["Živý úkol"])
        // Also with the filter in SQL off.
        let all = try await index.evaluate(TaskQuery(view: .today), context: context, prefilter: false)
        #expect(all.flatMap(\.tasks).count == 1)
    }

    @Test func aViewThatNamesTheArchiveGetsIt() async throws {
        try await indexer.sync()
        var query = TaskQuery(view: .today)
        query.folder = "Archive"
        #expect(try await index.tasks(query, context: context).flatMap(\.tasks).count == 2)
        query.folder = "/Archive/Deep/"
        #expect(try await index.tasks(query, context: context).flatMap(\.tasks).count == 1)
        query.folder = "Notes"
        #expect(try await index.tasks(query, context: context).flatMap(\.tasks).count == 1)
    }

    @Test func tasksOfOneNoteAndByIdentityAreNotFiltered() async throws {
        try await indexer.sync()
        let note = try #require(try await index.note(atPath: "Archive/old.md"))
        let own = try await index.tasks(inNote: note.id)
        #expect(own.count == 1)
        #expect(try await index.task(id: own[0].id) != nil)
    }

    @Test func aChangeOfTheRoleShowsWithoutReopeningTheIndex() async throws {
        try await indexer.sync()
        #expect(try await index.taskCounts(context: context).today == 1)
        try env.vault.setFolderRole(.archive, to: "Archive/Deep")
        #expect(try await index.taskCounts(context: context).today == 2)
        #expect(try await today() == ["Archivní úkol", "Živý úkol"])
        try env.vault.setFolderRole(.archive, to: nil)
        #expect(try await index.taskCounts(context: context).today == 3)
        try env.vault.setFolderRole(.archive, to: "Archive")
        #expect(try await index.taskCounts(context: context).today == 1)
    }

    @Test func aNoteMovedBackOutOfTheArchiveReturns() async throws {
        try await indexer.sync()
        try env.move("Archive/old.md", "Notes/old.md")
        try await indexer.sync()
        #expect(try await today() == ["Archivní úkol", "Živý úkol"])
        #expect(try await index.taskCounts(context: context).today == 2)
    }

    @Test func theTrashIsNotIndexed() async throws {
        let trashed = try env.vault.moveToTrash("Notes/live.md")
        #expect(trashed.hasPrefix(".trash/"))
        try await indexer.sync()
        try await indexer.sync(deep: true)
        #expect(try await index.notes().map(\.path).sorted() == ["Archive/Deep/older.md", "Archive/old.md"])
        #expect(try await index.stats().tasks == 2)
        // The way an event of the watcher reaches the indexer.
        try await indexer.apply([.changed(trashed), .subtreeChanged(".trash")])
        #expect(try await index.notes().count == 2)
        #expect(try await index.search("Živý").isEmpty)
    }

    @Test func rowsOfTheTrashLeftByAnOlderBuildAreNotCounted() async throws {
        try await indexer.sync()
        try await index.write { db in
            try db.execute(
                sql: """
                    INSERT INTO notes(id, uid, path, path_key, path_fold, name_key, title, mtime, size, hash)
                    VALUES (900, 'ghost', '.trash/g.md', '.trash/g.md', '.trash/g.md', 'g', 'g', 0, 0, 'h');
                    INSERT INTO tasks(task_id, note_id, ordinal, line, status, text, due, has_time, tags, source,
                      subtask_count, done_subtask_count)
                    VALUES ('ghost-task', 900, 0, 0, ' ', 'Z koše', '2026-12-11', 0, '[]', '- [ ] Z koše @2026-12-11', 0, 0);
                    """)
        }
        #expect(try await index.stats().tasks == 4)
        #expect(try await index.taskCounts(context: context).today == 1)
        #expect(try await today() == ["Živý úkol"])
    }
}
