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

    @Test func deletedNoteTextIsGoneFromTheDatabaseFiles() async throws {
        let env = try TestVault()
        let word = "kolibrikovo-tajemstvi"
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
}
