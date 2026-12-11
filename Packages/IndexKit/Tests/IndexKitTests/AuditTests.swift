import Foundation
import TasksKit
import Testing
import VaultKit

@testable import IndexKit

/// The audit of the last round: errors that must not delete data, history that must keep its identity, fragments
/// that must be read in their context.
struct AuditTests {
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

    // MARK: Errors do not delete

    @Test func aMovedRootWhileReadingIsAnErrorNotAProblemOfTheFile() throws {
        try env.write("a.md", "# A\n")
        let moved = env.root.deletingLastPathComponent().appendingPathComponent("moved-\(UUID().uuidString)")
        try FileManager.default.moveItem(at: env.root, to: moved)
        defer { try? FileManager.default.moveItem(at: moved, to: env.root) }
        let item = VaultIndexer.DiskItem(path: "a.md", isNote: true, size: 4, mtime: 1)
        #expect(throws: VaultError.self) {
            _ = try VaultIndexer.load(VaultIndexer.WorkItem(item: item, existingHash: nil), vault: env.vault)
        }
    }

    @Test func aNoteThatCannotBeReadNowKeepsItsRecord() async throws {
        try await write("a.md", "# Alfa\n\n- [ ] Úkol\n")
        let note = try #require(await index.note(atPath: "a.md"))
        let tasks = try await index.tasks(inNote: note.id).map(\.id)
        let url = URL(fileURLWithPath: env.path("a.md"))
        try FileManager.default.setAttributes(
            [.posixPermissions: 0, .modificationDate: Date(timeIntervalSince1970: 2_000_000_000)],
            ofItemAtPath: url.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: url.path) }
        // a change that is reported while the file is not readable
        try await indexer.apply([.changed("a.md")])
        let after = try await index.note(atPath: "a.md")
        // (a user who may read anything, such as root, reads it: nothing to check then)
        if after?.title == "Alfa", try await index.issues().contains(where: { $0.kind == .unreadable }) {
            #expect(try await index.tasks(inNote: note.id).map(\.id) == tasks)
            #expect(try await index.search("alfa").count == 1)
        }
        #expect(after?.id == note.id)
    }

    @Test func notesBelowAFolderThatCannotBeReadAreKept() async throws {
        try await write("Notes/a.md", "# Alfa\n")
        try await write("b.md", "# Beta\n")
        let folder = env.path("Notes")
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: folder)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder) }
        try await indexer.sync()
        try await indexer.apply([.subtreeChanged("Notes")])
        let paths = try await index.notes().map(\.path).sorted()
        #expect(paths.contains("b.md"))
        // unless the walk can read the folder anyway (root), the notes of the folder are still there
        if try await index.issues().contains(where: { $0.kind == .unreadable }) {
            #expect(paths == ["Notes/a.md", "b.md"])
        }
    }

    // MARK: History keeps its identity

    @Test(arguments: [true, false])
    func anUnchangedDoneLineIsNotTakenForTheCompletion(historyFirst: Bool) async throws {
        let history = "- [x] Pay @2026-12-01 every month done:2026-11-30"
        let open = "- [ ] Pay @2026-12-01 every month"
        let text = (historyFirst ? [history, open] : [open, history]).joined(separator: "\n") + "\n"
        try await write("a.md", text)
        let note = try #require(await index.note(atPath: "a.md"))
        let before = try await index.tasks(inNote: note.id)
        let historyID = try #require(before.first { $0.task.state == .done }).id
        let openIndex = try #require(before.first { $0.task.state == .open })
        let today = try #require(TaskDate("2026-12-01"))
        let completion = try #require(TaskItem.completeRecurring(in: text, line: openIndex.line, today: today))
        try await write("a.md", completion.text)
        let after = try await index.tasks(inNote: note.id)
        let completed = try #require(after.first { $0.line == completion.completedLine })
        let reopened = try #require(after.first { $0.line == completion.openLine })
        #expect(completed.id == openIndex.id)
        #expect(reopened.id != openIndex.id && reopened.id != historyID)
        let historyAfter = try #require(after.first { $0.task.state == .done && $0.id == historyID })
        #expect(historyAfter.task.completedOn == TaskDate("2026-11-30"))
    }

    @Test func anUnchangedOpenLineIsNotTakenForTheNewOccurrence() async throws {
        // another open task of the same series (a later date) is not the occurrence that the completion created
        let text = "- [ ] Pay @2026-12-01 every month\n- [ ] Pay @2027-01-01 every month\n"
        try await write("a.md", text)
        let note = try #require(await index.note(atPath: "a.md"))
        let before = try await index.tasks(inNote: note.id)
        let today = try #require(TaskDate("2026-12-01"))
        let completion = try #require(TaskItem.completeRecurring(in: text, line: 0, today: today))
        try await write("a.md", completion.text)
        let after = try await index.tasks(inNote: note.id)
        #expect(after.first { $0.line == completion.completedLine }?.id == before[0].id)
        #expect(
            after.last { $0.task.due?.date == TaskDate("2027-01-01") && $0.task.state == .open }?.id == before[1].id)
    }

    // MARK: Fragments are read in their context

    @Test(arguments: [
        "- [ ] Rodič\n    - [ ] Dítě %% @2026-12-11 #secret !!!\n%%\n",
        "- [ ] Rodič\n  - [ ] Dítě\n        - [ ] Vnuk %% @2026-12-11 #secret !!!\n%%\n",
        "> - [ ] Rodič\n>     - [ ] Dítě %% @2026-12-11 #secret !!!\n> %%\n",
        "1. Rodič\n   - [ ] Dítě %% @2026-12-11 #secret !!!\n%%\n",
    ])
    func aCommentedSubtaskIsReadLikeTheNoteReadsIt(text: String) async throws {
        try await write("a.md", text)
        let note = try #require(await index.note(atPath: "a.md"))
        let stored = try await index.tasks(inNote: note.id)
        let truth = TaskItem.parseAll(in: text)
        #expect(stored.count == truth.count)
        for (indexed, expected) in zip(stored, truth) {
            #expect(indexed.line == expected.lineNumber)
            #expect(indexed.task.due == expected.due)
            #expect(indexed.task.tags == expected.tags)
            #expect(indexed.task.priority == expected.priority)
            #expect(indexed.task.text == expected.text)
        }
        let child = try #require(stored.first { $0.task.text.hasPrefix("Dítě") || $0.task.text.hasPrefix("Vnuk") })
        #expect(child.task.due == nil && child.task.tags.isEmpty && child.task.priority == nil)
        let context = TaskViewContext(today: try #require(TaskDate("2026-12-11")))
        let noDate = try await index.tasks(TaskQuery(view: .noDate), context: context).flatMap(\.tasks)
        #expect(noDate.contains { $0.id == child.id })
    }
}
