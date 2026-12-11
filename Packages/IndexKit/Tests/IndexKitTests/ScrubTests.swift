import Foundation
import Testing

@testable import IndexKit

/// A note that leaves the index (it was locked, docs/16) must not stay readable in the files of the index.
@Suite struct ScrubTests {
    private func files(containing word: String, in directory: URL) throws -> [String] {
        let names = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        return try names.filter { name in
            try Data(contentsOf: directory.appendingPathComponent(name)).range(of: Data(word.utf8)) != nil
        }
    }

    private func taskIDs(_ index: VaultIndex, _ path: String) async throws -> [String] {
        let note = try #require(try await index.note(atPath: path))
        return try await index.tasks(inNote: note.id).map(\.id)
    }

    @Test func deletedNoteTextIsGoneFromTheDatabaseFiles() async throws {
        let env = try TestVault()
        let word = "kolibrikovotajemstvi"
        try env.write("Secret.md", "# Secret\n\n\(word)\n")
        try env.write("Other.md", "# Other\n\nnothing special\n")
        let index = try env.openIndex()
        let indexer = VaultIndexer(vault: env.vault, index: index)
        _ = try await indexer.sync()
        #expect(try await index.search(word).count == 1)
        #expect(try !files(containing: word, in: env.indexDirectory).isEmpty)

        try env.remove("Secret.md")
        _ = try await indexer.sync()
        #expect(try await index.search(word).isEmpty)
        try await index.scrub()
        #expect(try files(containing: word, in: env.indexDirectory).isEmpty)
        // The index still works.
        #expect(try await index.notes().map(\.path) == ["Other.md"])
    }

    @Test func taskTextOfARemovedNoteIsGoneFromTheDatabaseFiles() async throws {
        let env = try TestVault()
        let word = "papousekplanovani"
        try env.write("Secret.md", "# Secret\n\n- [ ] \(word) tomorrow\n- [x] done \(word)\n")
        let index = try env.openIndex()
        let indexer = VaultIndexer(vault: env.vault, index: index)
        _ = try await indexer.sync()
        #expect(try await taskIDs(index, "Secret.md").count == 2)
        try env.remove("Secret.md")
        _ = try await indexer.sync()
        try await index.scrub()
        // The ids of the tasks are kept for a while (a move arrives as a removal and a creation), their text is not.
        #expect(try files(containing: word, in: env.indexDirectory).isEmpty)
    }

    @Test func aTaskMovedAsARemovalAndACreationKeepsItsId() async throws {
        let env = try TestVault()
        try env.write("A.md", "# A\n\n- [ ] write the report\n")
        let index = try env.openIndex()
        let indexer = VaultIndexer(vault: env.vault, index: index)
        _ = try await indexer.sync()
        let before = try await taskIDs(index, "A.md")
        try env.remove("A.md")
        try env.write("Elsewhere.md", "# Elsewhere\n\n- [ ] write the report\n")
        _ = try await indexer.sync()
        #expect(try await taskIDs(index, "Elsewhere.md") == before)
    }
}
