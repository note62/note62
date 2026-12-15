import Foundation
import Testing
import VaultKit

@testable import IndexKit

/// The comparison of the index with the disk (#575): what counts as a note, and how a row can stay in the index
/// without a file. Every scenario ends with a run of the indexer that has to bring the two to the same set.
@Suite struct IndexComparisonTests {
    private struct Fixture {
        var env: TestVault
        var index: VaultIndex
        var indexer: VaultIndexer
    }

    private func makeIndexed(_ files: [String: String] = [:]) async throws -> Fixture {
        let env = try TestVault()
        for (path, text) in files { try env.write(path, text) }
        let index = try env.openIndex()
        let indexer = VaultIndexer(vault: env.vault, index: index)
        try await indexer.sync()
        return Fixture(env: env, index: index, indexer: indexer)
    }

    @Test func consistentVaultHasNoDifference() async throws {
        let fx = try await makeIndexed([
            "a.md": "# A", "Sub/b.md": "# B", "Upper.MD": "# U", ".obsidian/plugins/x/README.md": "# Hidden",
            ".trash/gone.md": "# Trash", ".git/notes.md": "# Git", "plain.markdown": "# Not a note",
            "locked.md.n62lock": "locked",
        ])
        let result = try await fx.index.compareNotes(with: fx.env.vault)
        #expect(result.isConsistent)
        #expect(result.indexNotes == result.diskNotes)
        #expect(result.indexNotesInHiddenFolders == 1)
        // What counts as a note: `.md` in any letter case, in hidden folders too; not `.markdown`, `.n62lock`, the
        // trash and `.git`.
        let paths = try await fx.index.read { db in
            try String.fetchAll(db, sql: "SELECT path FROM notes ORDER BY path")
        }
        #expect(paths == [".obsidian/plugins/x/README.md", "Sub/b.md", "Upper.MD", "a.md"])
    }

    @Test func deletedWithoutEventStaysUntilTheNextRun() async throws {
        let fx = try await makeIndexed(["a.md": "# A", "b.md": "# B"])
        try fx.env.remove("b.md")
        try await fx.indexer.apply([.changed("a.md")])  // an event for another file
        var result = try await fx.index.compareNotes(with: fx.env.vault)
        #expect(result.entries == [.init(path: "b.md", side: .indexOnly, reason: .missing)])
        #expect(result.indexNotes == result.diskNotes + 1)
        try await fx.indexer.sync()
        result = try await fx.index.compareNotes(with: fx.env.vault)
        #expect(result.isConsistent)
    }

    @Test func newIgnorePatternDropsTheRowsOnTheNextRun() async throws {
        let fx = try await makeIndexed(["a.md": "# A", "Drafts/d.md": "# D"])
        let ignoring = try Vault.open(at: fx.env.root, ignore: IgnoreRules(patterns: ["Drafts/"]))
        var result = try await fx.index.compareNotes(with: ignoring)
        #expect(result.entries == [.init(path: "Drafts/d.md", side: .indexOnly, reason: .ignored)])
        try await VaultIndexer(vault: ignoring, index: fx.index).sync()
        result = try await fx.index.compareNotes(with: ignoring)
        #expect(result.isConsistent)
    }

    @Test func noteReplacedBySymbolicLinkIsRemoved() async throws {
        let fx = try await makeIndexed(["a.md": "# A", "real.md": "# Real"])
        try fx.env.remove("a.md")
        try FileManager.default.createSymbolicLink(
            atPath: fx.env.path("a.md"), withDestinationPath: fx.env.path("real.md"))
        var result = try await fx.index.compareNotes(with: fx.env.vault)
        #expect(result.entries == [.init(path: "a.md", side: .indexOnly, reason: .symbolicLink)])
        try await fx.indexer.apply([.changed("a.md")])
        result = try await fx.index.compareNotes(with: fx.env.vault)
        #expect(result.isConsistent)
    }

    @Test func folderReplacedBySymbolicLinkIsRemoved() async throws {
        let fx = try await makeIndexed(["Sub/b.md": "# B", "Other/c.md": "# C"])
        try fx.env.remove("Sub")
        try FileManager.default.createSymbolicLink(
            atPath: fx.env.path("Sub"), withDestinationPath: fx.env.path("Other"))
        var result = try await fx.index.compareNotes(with: fx.env.vault)
        #expect(result.entries == [.init(path: "Sub/b.md", side: .indexOnly, reason: .symbolicLink)])
        try await fx.indexer.apply([.subtreeChanged("Sub")])
        result = try await fx.index.compareNotes(with: fx.env.vault)
        #expect(result.isConsistent)
    }

    @Test func noteReplacedByFolderIsRemoved() async throws {
        let fx = try await makeIndexed(["a.md": "# A"])
        try fx.env.remove("a.md")
        try FileManager.default.createDirectory(atPath: fx.env.path("a.md"), withIntermediateDirectories: true)
        var result = try await fx.index.compareNotes(with: fx.env.vault)
        #expect(result.entries == [.init(path: "a.md", side: .indexOnly, reason: .notRegularFile)])
        try await fx.indexer.apply([.changed("a.md")])
        result = try await fx.index.compareNotes(with: fx.env.vault)
        #expect(result.isConsistent)
    }

    @Test func renamedToAnotherExtensionIsRemoved() async throws {
        let fx = try await makeIndexed(["a.md": "# A"])
        try fx.env.move("a.md", "a.txt")
        try await fx.indexer.apply([.changed("a.md"), .changed("a.txt")])
        let result = try await fx.index.compareNotes(with: fx.env.vault)
        #expect(result.isConsistent)
    }

    @Test func letterCaseRenameReportedByTheNewNameOnly() async throws {
        let fx = try await makeIndexed(["Sub/Note.md": "# N"])
        try fx.env.move("Sub/Note.md", "Sub/note.md")
        try await fx.indexer.apply([.changed("Sub/note.md")])
        var result = try await fx.index.compareNotes(with: fx.env.vault)
        #expect(result.isConsistent)
        try fx.env.move("Sub", "sub")
        try await fx.indexer.apply([.subtreeChanged("sub")])
        result = try await fx.index.compareNotes(with: fx.env.vault)
        #expect(result.isConsistent)
        #expect(result.indexNotes == 1)
    }

    @Test func differentSpellingIsNamedByTheComparison() async throws {
        let fx = try await makeIndexed(["Note.md": "# N"])
        try fx.env.move("Note.md", "note.md")
        let result = try await fx.index.compareNotes(with: fx.env.vault)
        // On a case-insensitive volume the old spelling is the same file; either way the two differ only by letter case.
        #expect(
            result.entries.contains { $0.reason == .otherSpelling("note.md") }
                || result.entries.contains { $0.reason == .missing })
        #expect(!result.isConsistent)
    }

    @Test func unicodeFormsOfTheSameNameAreOneNote() async throws {
        let nfd = "Cafe\u{301}.md"
        let nfc = "Caf\u{E9}.md"
        let fx = try await makeIndexed([nfd: "# C"])
        try await fx.indexer.apply([.changed(nfc)])
        try await fx.indexer.apply([.changed(nfd)])
        let result = try await fx.index.compareNotes(with: fx.env.vault)
        #expect(result.isConsistent)
        #expect(result.indexNotes == 1)
    }

    @Test func folderMovedAwayWithEventForTheNewPlaceOnly() async throws {
        let fx = try await makeIndexed(["Old/a.md": "# A one", "Old/b.md": "# B two"])
        try fx.env.move("Old", "New")
        try await fx.indexer.apply([.subtreeChanged("New")])
        // The old rows stay until a run looks at the old place; the comparison says so.
        let result = try await fx.index.compareNotes(with: fx.env.vault)
        #expect(Set(result.indexOnly.map(\.path)).isSubset(of: ["Old/a.md", "Old/b.md"]))
        try await fx.indexer.apply([.subtreeChanged("Old")])
        #expect(try await fx.index.compareNotes(with: fx.env.vault).isConsistent)
    }

    @Test func skippedNoteIsReportedWithItsProblem() async throws {
        let fx = try await makeIndexed(["a.md": "# A"])
        try fx.env.writeData("bad.md", Data([0xFF, 0xFE, 0xFD, 0x80]))
        try await VaultIndexer(vault: fx.env.vault, index: fx.index).sync()
        let result = try await fx.index.compareNotes(with: fx.env.vault)
        #expect(result.entries == [.init(path: "bad.md", side: .diskOnly, reason: .problem(.notUTF8))])
    }

    @Test func newFileBeforeTheRunIsNotIndexed() async throws {
        let fx = try await makeIndexed(["a.md": "# A"])
        try fx.env.write("new.md", "# New")
        let result = try await fx.index.compareNotes(with: fx.env.vault)
        #expect(result.entries == [.init(path: "new.md", side: .diskOnly, reason: .notIndexed)])
        try await fx.indexer.sync()
        #expect(try await fx.index.compareNotes(with: fx.env.vault).isConsistent)
    }
}
