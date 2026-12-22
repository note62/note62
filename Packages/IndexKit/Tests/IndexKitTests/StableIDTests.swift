import Foundation
import GRDB
import Testing
import VaultKit

@testable import IndexKit

/// The shared stable ID of a note (`id`, docs/01 and docs/02): read from the file as written into `notes.stable_id`,
/// found by an indexed lookup, the same winner for copies of a file, and hidden from the properties and the search.
struct StableIDTests {
    static let id = "3f2b8c1e-4d5a-4e6f-8a9b-0c1d2e3f4a5b"

    let env: TestVault
    let index: VaultIndex
    let indexer: VaultIndexer

    init() throws {
        env = try TestVault()
        index = try env.openIndex()
        indexer = VaultIndexer(vault: env.vault, index: index)
    }

    @Test func theIDIsReadFromTheFile() async throws {
        try env.write("a.md", "---\nid: \(Self.id.uppercased())\ntitle: A\n---\nBody\n")
        try env.write("plain.md", "Body\n")
        try env.write("list.md", "---\nid: [42]\n---\nBody\n")
        try await indexer.sync()
        let note = try #require(try await index.note(stableID: Self.id.uppercased()))
        #expect(note.path == "a.md")
        #expect(note.stableID == Self.id.uppercased())
        #expect(note.frontmatterJSON == "{\"title\":\"A\"}")
        // As written: another case is another ID.
        #expect(try await index.note(stableID: Self.id) == nil)
        #expect(try await index.note(atPath: "plain.md")?.stableID == nil)
        let list = try #require(try await index.note(atPath: "list.md"))
        #expect(list.stableID == nil)
        #expect(list.frontmatterJSON == "{}")
        let stored = try await index.read { db in
            try String.fetchOne(db, sql: "SELECT stable_id FROM notes WHERE path = 'a.md'")
        }
        #expect(stored == Self.id.uppercased())
    }

    @Test func theIndexFindsNotesByAnyText() async throws {
        try env.write("a.md", "---\nid: meeting-notes\n---\nBody\n")
        try env.write("b.md", "---\ntitle: B\nid: 42\n---\nBody\n")
        try env.write("c.md", "---\nid: \"Plan: 2027\"\n---\nBody\n")
        try await indexer.sync()
        #expect(try await index.note(stableID: "meeting-notes")?.path == "a.md")
        #expect(try await index.note(stableID: "42")?.path == "b.md")
        #expect(try await index.note(stableID: "Plan: 2027")?.path == "c.md")
        #expect(try await index.note(stableID: "meeting") == nil)
    }

    @Test func anEditedIDIsSimplyTheNewOne() async throws {
        try env.write("a.md", "---\nid: \(Self.id)\n---\nBody\n")
        try await indexer.sync()
        try env.write("a.md", "---\nid: renamed\n---\nBody\n")
        try await indexer.sync()
        #expect(try await index.note(stableID: Self.id) == nil)
        #expect(try await index.note(stableID: "renamed")?.path == "a.md")
        try env.write("a.md", "Body\n")
        try await indexer.sync()
        #expect(try await index.note(stableID: "renamed") == nil)
    }

    /// Duplicates are left alone: a link by the ID opens the note whose path sorts first, on every device.
    /// The tasks carry the stable ID of their note and their identity within it (iCal, #1030).
    @Test func tasksCarryTheStableIDOfTheirNote() async throws {
        try env.write("a.md", "---\nid: plan\n---\n- [ ] One\n- [ ] Two ^b2\n")
        try env.write("plain.md", "- [ ] Three\n")
        try await indexer.sync()
        let tasks = try await index.allTasks()
        #expect(tasks.map(\.noteStableID) == ["plan", "plan", nil])
        #expect(tasks[0].idInNote == tasks[0].id)
        #expect(!tasks[0].id.contains("^"))
        #expect(tasks[1].idInNote == "^b2")
        #expect(tasks[1].id.hasSuffix("^b2") && tasks[1].id != "^b2")
    }

    @Test func copiesOfAFileHaveOneWinnerByPath() async throws {
        let text = "---\nid: shared\n---\nBody\n"
        for path in ["b/copy.md", "a.md", "B.md", "a 2.md"] { try env.write(path, text) }
        try await indexer.sync()
        // By the bytes of the path key: upper case before lower case, a space before a dot.
        #expect(try await index.notes(stableID: "shared").map(\.path) == ["B.md", "a 2.md", "a.md", "b/copy.md"])
        #expect(try await index.note(stableID: "shared")?.path == "B.md")
        try env.remove("B.md")
        try await indexer.sync()
        #expect(try await index.note(stableID: "shared")?.path == "a 2.md")
    }

    @Test func theSearchNeitherFindsNorShowsTheID() async throws {
        try env.write("a.md", "---\nid: \(Self.id)\n---\nnote62 apple\n")
        try env.write("b.md", "---\ntitle: Pear\nid: \(Self.id)\n---\npear\n")
        try await indexer.sync()
        #expect(try await index.search("3f2b8c1e").isEmpty)
        let hits = try await index.search("apple")
        #expect(hits.map(\.note.path) == ["a.md"])
        #expect(!hits[0].snippet.text.contains("3f2b8c1e"))
        #expect(try await index.search("pear").map(\.note.path) == ["b.md"])
    }

    /// An index of the first form of the key (`note62_id`): the column takes the new name and its index follows; the
    /// rows are rebuilt by the content version that came with it.
    @Test func theMigrationRenamesTheColumn() throws {
        let queue = try DatabaseQueue()
        let migrator = Schema.migrator()
        try migrator.migrate(queue, upTo: "v5")
        try migrator.migrate(queue)
        let columns = try queue.read { db in try db.columns(in: "notes").map(\.name) }
        #expect(columns.contains("stable_id"))
        #expect(!columns.contains("note62_id"))
        let indexes = try queue.read { db in try db.indexes(on: "notes").map(\.name) }
        #expect(indexes.contains("notes_stable_id"))
        #expect(!indexes.contains("notes_note62_id"))
    }

    /// A generated vault of thousands of notes, most with an ID and some copies: the lookup is one indexed query, and
    /// the first sync costs about what it did without IDs.
    @Test func lookupInALargeVault() async throws {
        let count = 3000
        var ids: [String] = []
        for number in 0..<count {
            let id = UUID().uuidString.lowercased()
            ids.append(id)
            let head = number % 10 == 0 ? "" : "---\ntags: [bulk]\nid: \(id)\n---\n"
            try env.write("Folder \(number / 100)/Note \(number).md", head + "# Note \(number)\n\nText \(number).\n")
        }
        // Ten copies of one note made in Finder.
        let copied = ids[1]
        for copy in 0..<10 {
            try env.write(
                "Copies/Note 1 \(copy).md", "---\nid: \(copied)\n---\n# Copy\n")
        }
        let clock = ContinuousClock()
        let started = clock.now
        try await indexer.sync()
        print("STABLE-ID first sync of \(count + 10) notes: \(clock.now - started)")
        let lookups = clock.now
        for number in stride(from: 1, to: count, by: 10) {
            #expect(try await index.note(stableID: ids[number])?.path != nil)
        }
        let elapsed = clock.now - lookups
        print("STABLE-ID 300 lookups: \(elapsed)")
        // No time limit here: the suite runs in parallel. That the lookup is one indexed query is checked by the plan.
        #expect(try await index.note(stableID: ids[10]) == nil)
        #expect(try await index.note(stableID: copied)?.path == "Copies/Note 1 0.md")
        #expect(try await index.notes(stableID: copied).count == 11)
        let plan = try await index.read { db in
            try Row.fetchAll(db, sql: "EXPLAIN QUERY PLAN SELECT id FROM notes WHERE stable_id = 'x' ORDER BY path_key")
                .map { $0["detail"] as String }.joined(separator: "; ")
        }
        #expect(plan.contains("notes_stable_id"), "\(plan)")
    }
}
