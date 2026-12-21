import Foundation
import GRDB
import Testing
import VaultKit

@testable import IndexKit

/// The shared stable ID of a note (`note62-id`, docs/01 and docs/02): read from the file into `notes.note62_id`, found
/// by an indexed lookup, the same winner for copies of a file, and hidden from the properties and the search.
struct StableIDTests {
    static let id = "3f2b8c1e-4d5a-4e6f-8a9b-0c1d2e3f4a5b"
    static let uuid = UUID(uuidString: id)!

    let env: TestVault
    let index: VaultIndex
    let indexer: VaultIndexer

    init() throws {
        env = try TestVault()
        index = try env.openIndex()
        indexer = VaultIndexer(vault: env.vault, index: index)
    }

    @Test func theIDIsReadFromTheFile() async throws {
        try env.write("a.md", "---\nnote62-id: \(Self.id.uppercased())\ntitle: A\n---\nBody\n")
        try env.write("plain.md", "Body\n")
        try env.write("invalid.md", "---\nnote62-id: 42\n---\nBody\n")
        try await indexer.sync()
        let note = try #require(try await index.note(stableID: Self.uuid))
        #expect(note.path == "a.md")
        #expect(note.stableID == Self.uuid)
        #expect(note.frontmatterJSON == "{\"title\":\"A\"}")
        #expect(try await index.note(atPath: "plain.md")?.stableID == nil)
        let invalid = try #require(try await index.note(atPath: "invalid.md"))
        #expect(invalid.stableID == nil)
        #expect(invalid.frontmatterJSON == "{}")
        let stored = try await index.read { db in
            try String.fetchOne(db, sql: "SELECT note62_id FROM notes WHERE path = 'a.md'")
        }
        #expect(stored == Self.id)
    }

    @Test func anEditedIDIsSimplyTheNewOne() async throws {
        try env.write("a.md", "---\nnote62-id: \(Self.id)\n---\nBody\n")
        try await indexer.sync()
        let other = UUID()
        try env.write("a.md", "---\nnote62-id: \(other.uuidString.lowercased())\n---\nBody\n")
        try await indexer.sync()
        #expect(try await index.note(stableID: Self.uuid) == nil)
        #expect(try await index.note(stableID: other)?.path == "a.md")
        try env.write("a.md", "Body\n")
        try await indexer.sync()
        #expect(try await index.note(stableID: other) == nil)
    }

    @Test func copiesOfAFileHaveOneWinnerByPath() async throws {
        let text = "---\nnote62-id: \(Self.id)\n---\nBody\n"
        for path in ["b/copy.md", "a.md", "B.md", "a 2.md"] { try env.write(path, text) }
        try await indexer.sync()
        // By the bytes of the path key: upper case before lower case, a space before a dot.
        #expect(try await index.notes(stableID: Self.uuid).map(\.path) == ["B.md", "a 2.md", "a.md", "b/copy.md"])
        #expect(try await index.note(stableID: Self.uuid)?.path == "B.md")
        try env.remove("B.md")
        try await indexer.sync()
        #expect(try await index.note(stableID: Self.uuid)?.path == "a 2.md")
    }

    @Test func theSearchNeitherFindsNorShowsTheID() async throws {
        try env.write("a.md", "---\nnote62-id: \(Self.id)\n---\nnote62 apple\n")
        try env.write("b.md", "---\ntitle: Pear\nnote62-id: \(Self.id)\n---\npear\n")
        try await indexer.sync()
        #expect(try await index.search("3f2b8c1e").isEmpty)
        #expect(try await index.search("note62-id").map(\.note.path) == [])
        let hits = try await index.search("apple")
        #expect(hits.map(\.note.path) == ["a.md"])
        #expect(!hits[0].snippet.text.contains("3f2b8c1e"))
        #expect(try await index.search("pear").map(\.note.path) == ["b.md"])
    }

    /// An index made before the column existed: an ID the user typed in is read from the stored text by the rules of a
    /// fresh index, and the stored frontmatter no longer lists it.
    @Test func theMigrationReadsStoredIDs() throws {
        let queue = try DatabaseQueue()
        let migrator = Schema.migrator()
        try migrator.migrate(queue, upTo: "v4")
        let rows: [(Int, String?)] = [
            (1, "{\"note62-id\":\"\(Self.id.uppercased())\",\"title\":\"A\"}"), (2, "{\"note62-id\":42}"),
            (3, "{\"title\":\"note62-id\"}"), (4, nil), (5, "{\"note62-id\":\"\(Self.id)\"}"),
            (6, "{\"note62-id\":\"\(Self.id)\",\"summary\":\"orchard\"}"),
        ]
        try queue.write { db in
            for (id, json) in rows {
                try db.execute(
                    sql: """
                        INSERT INTO notes(id, uid, path, path_key, path_fold, name_key, title, mtime, size, hash, frontmatter)
                        VALUES (?,?,?,?,?,?,?,?,?,?,?)
                        """,
                    arguments: [id, "u\(id)", "\(id).md", "\(id).md", "\(id)", "\(id)", "T", 1.0, 1, "h", json])
            }
            try db.execute(
                sql:
                    "INSERT INTO notes_fts(rowid, title, body) VALUES (1, 'A', ?), (2, 'B', ?), (5, 'E', ?), (6, 'F', ?)",
                arguments: [
                    "---\ntitle: A\nnote62-id: \(Self.id.uppercased())\n---\nApple\n",
                    "---\nnote62-id: 42\n---\nPear\n",
                    // A block scalar is a UUID in the stored JSON, but no valid ID (docs/02).
                    "---\nnote62-id: |-\n  \(Self.id)\n---\nPlum\n",
                    // A multiline flow mapping: the ID line holds another property, so it stays.
                    "---\n{\nnote62-id: \(Self.id), summary: orchard\n}\n---\nFig\n",
                ])
        }
        try migrator.migrate(queue)
        let result = try queue.read { db in
            try Row.fetchAll(db, sql: "SELECT note62_id, frontmatter FROM notes ORDER BY id").map {
                [$0["note62_id"] as String?, $0["frontmatter"] as String?]
            }
        }
        #expect(
            result == [
                [Self.id, "{\"title\":\"A\"}"], [nil, "{}"], [nil, "{\"title\":\"note62-id\"}"], [nil, nil],
                [nil, "{}"], [Self.id, "{\"summary\":\"orchard\"}"],
            ])
        // The searched text of an indexed note leaves the valid ID out at once; an invalid one stays.
        let bodies = try queue.read { db in try String.fetchAll(db, sql: "SELECT body FROM notes_fts ORDER BY rowid") }
        #expect(
            bodies == [
                "---\ntitle: A\n\n---\nApple\n", "---\nnote62-id: 42\n---\nPear\n",
                "---\nnote62-id: |-\n  \(Self.id)\n---\nPlum\n",
                "---\n{\nnote62-id: \(Self.id), summary: orchard\n}\n---\nFig\n",
            ])
    }

    /// A generated vault of thousands of notes, most with an ID and some copies: the lookup is one indexed query, and
    /// the first sync costs about what it did without IDs.
    @Test func lookupInALargeVault() async throws {
        let count = 3000
        var ids: [UUID] = []
        for number in 0..<count {
            let id = UUID()
            ids.append(id)
            let head = number % 10 == 0 ? "" : "---\ntags: [bulk]\nnote62-id: \(id.uuidString.lowercased())\n---\n"
            try env.write("Folder \(number / 100)/Note \(number).md", head + "# Note \(number)\n\nText \(number).\n")
        }
        // Ten copies of one note made in Finder.
        let copied = ids[1]
        for copy in 0..<10 {
            try env.write(
                "Copies/Note 1 \(copy).md", "---\nnote62-id: \(copied.uuidString.lowercased())\n---\n# Copy\n")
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
            try Row.fetchAll(db, sql: "EXPLAIN QUERY PLAN SELECT id FROM notes WHERE note62_id = 'x' ORDER BY path_key")
                .map { $0["detail"] as String }.joined(separator: "; ")
        }
        #expect(plan.contains("notes_note62_id"), "\(plan)")
    }
}
