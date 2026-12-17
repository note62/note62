import Foundation
import Testing

@testable import GitKit

@Suite("GitKit: status snapshot for the window")
struct GitStatusSnapshotTests {
    private func snapshot(_ repo: TestRepository, vault: String = "") async throws -> GitStatusSnapshot {
        let url = vault.isEmpty ? repo.root : repo.root.appendingPathComponent(vault)
        let reader = try #require(await LibGit2Locator().repository(forVault: url))
        return try await GitStatusSnapshot.read(from: reader)
    }

    @Test func cleanRepositoryHasBranchAndNoMarks() async throws {
        let repo = try TestRepository(branch: "main")
        try repo.commit(["a.md": "a\n"], message: "first")
        let result = try await snapshot(repo)
        #expect(result.head == .branch("main"))
        #expect(result.counts.isClean)
        #expect(result.mark(forFile: "a.md") == nil)
    }

    @Test func countsAndFileMarks() async throws {
        let repo = try TestRepository()
        try repo.commit(["a.md": "a\n", "b.md": "b\n", "c.md": "c\n"], message: "first")
        try repo.write("a.md", "changed\n")
        try repo.write("new.md", "new\n")
        try repo.delete("c.md")
        let result = try await snapshot(repo)
        #expect(result.counts == GitStatusCounts(modified: 1, added: 1, deleted: 1, conflicted: 0))
        #expect(result.mark(forFile: "a.md") == .modified)
        #expect(result.mark(forFile: "new.md") == .added)
        #expect(result.mark(forFile: "c.md") == .deleted)
        #expect(result.mark(forFile: "b.md") == nil)
    }

    @Test func folderTakesTheStrongestStateBelowIt() async throws {
        let repo = try TestRepository()
        try repo.commit(["x/a.md": "a\n", "x/y/b.md": "b\n", "z/c.md": "c\n"], message: "first")
        try repo.write("x/y/b.md", "changed\n")
        try repo.write("x/new.md", "new\n")
        try repo.delete("z/c.md")
        let result = try await snapshot(repo)
        #expect(result.mark(forFolder: "x") == .modified)
        #expect(result.mark(forFolder: "x/y") == .modified)
        // A deleted file shows its folder as changed.
        #expect(result.mark(forFolder: "z") == .modified)
    }

    @Test func conflictBeatsEverythingInFolderMark() async throws {
        let repo = try TestRepository()
        try repo.commit(["x/a.md": "a\n", "x/b.md": "b\n"], message: "first")
        try repo.write("x/b.md", "changed\n")
        try repo.makeConflict("x/a.md")
        let result = try await snapshot(repo)
        #expect(result.mark(forFile: "x/a.md") == .conflicted)
        #expect(result.mark(forFolder: "x") == .conflicted)
        #expect(result.counts.conflicted == 1)
    }

    @Test func vaultInSubfolderMarksOnlyItsOwnFiles() async throws {
        let repo = try TestRepository()
        try repo.commit(["Vault/a.md": "a\n", "other.md": "o\n"], message: "first")
        try repo.write("Vault/a.md", "changed\n")
        try repo.write("other.md", "changed\n")
        let result = try await snapshot(repo, vault: "Vault")
        #expect(result.files == [GitFileStatus(path: "a.md", state: .modified)])
        #expect(result.mark(forFile: "other.md") == nil)
    }

    @Test func marksMatchAcrossUnicodeNormalization() {
        let decomposed = "Cafe\u{301}.md"
        let result = GitStatusSnapshot(head: .branch("main"), files: [GitFileStatus(path: decomposed, state: .added)])
        #expect(result.mark(forFile: "Caf\u{E9}.md") == .added)
    }

    @Test func folderMarkSurvivesNameStartingWithCombiningMark() {
        let result = GitStatusSnapshot(
            head: .branch("main"), files: [GitFileStatus(path: "folder/\u{301}note.md", state: .modified)])
        #expect(result.mark(forFolder: "folder") == .modified)
    }

    @Test func headNames() throws {
        #expect(GitHead.branch("feature/x").displayName == "feature/x")
        #expect(GitHead.unborn(branch: "main").displayName == "main")
        let detached = GitHead.detached(commit: "0123456789abcdef0123456789abcdef01234567")
        #expect(detached.displayName == "0123456")
        #expect(detached.isDetached)
        #expect(!GitHead.branch("main").isDetached)
    }

    @Test func detachedHeadFromRepository() async throws {
        let repo = try TestRepository()
        try repo.commit(["a.md": "a\n"], message: "first")
        let hash = try repo.headCommit()
        try repo.detachHead(at: hash)
        let result = try await snapshot(repo)
        #expect(result.head == .detached(commit: hash))
        #expect(result.head.displayName == String(hash.prefix(7)))
    }
}
