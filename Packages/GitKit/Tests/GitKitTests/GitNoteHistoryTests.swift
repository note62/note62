import Foundation
import Testing

@testable import GitKit

@Suite("GitKit: history source and comparison with HEAD")
struct GitNoteHistoryTests {
    private func reader(_ repo: TestRepository, vault: String = "") async throws -> any GitStateReading {
        let url = vault.isEmpty ? repo.root : repo.root.appendingPathComponent(vault)
        return try #require(await LibGit2Locator().repository(forVault: url))
    }

    // MARK: - Choosing the source

    @Test func sourcesListOnlyWhatHasVersions() {
        #expect(NoteHistorySource.available(appVersions: 0, gitCommits: 0, repositoryAvailable: true).isEmpty)
        #expect(NoteHistorySource.available(appVersions: 3, gitCommits: 0, repositoryAvailable: true) == [.app])
        #expect(NoteHistorySource.available(appVersions: 0, gitCommits: 2, repositoryAvailable: true) == [.git])
        #expect(NoteHistorySource.available(appVersions: 3, gitCommits: 2, repositoryAvailable: true) == [.app, .git])
    }

    @Test func gitIsLeftOutWithoutAReadableRepository() {
        #expect(NoteHistorySource.available(appVersions: 3, gitCommits: 2, repositoryAvailable: false) == [.app])
    }

    @Test func gitIsPreferredWhenBothExist() {
        #expect(NoteHistorySource.preferred(from: [.app, .git]) == .git)
        #expect(NoteHistorySource.preferred(from: [.app]) == .app)
        #expect(NoteHistorySource.preferred(from: []) == nil)
    }

    // MARK: - Against HEAD

    @Test func unchangedFileMatchesHead() async throws {
        let repo = try TestRepository()
        try repo.commit(["a.md": "one\ntwo\n"], message: "first")
        let result = try await GitHeadComparison.compare(
            reader: try await reader(repo), path: "a.md", current: "one\ntwo\n")
        #expect(result == .unchanged)
    }

    @Test func editedFileGivesTheTextOfHead() async throws {
        let repo = try TestRepository()
        try repo.commit(["a.md": "one\ntwo\n"], message: "first")
        let result = try await GitHeadComparison.compare(
            reader: try await reader(repo), path: "a.md", current: "one\nthree\n")
        #expect(result == .differs(headText: "one\ntwo\n"))
    }

    @Test func crlfFileMatchesTheNormalizedEditorText() async throws {
        let repo = try TestRepository()
        try repo.commit(["a.md": "one\r\ntwo\r\n"], message: "first")
        let git = try await reader(repo)
        let normalize: @Sendable (String) -> String = { $0.replacingOccurrences(of: "\r\n", with: "\n") }
        let raw = try await GitHeadComparison.compare(reader: git, path: "a.md", current: "one\ntwo\n")
        #expect(raw == .differs(headText: "one\r\ntwo\r\n"))
        let same = try await GitHeadComparison.compare(
            reader: git, path: "a.md", current: "one\ntwo\n", normalize: normalize)
        #expect(same == .unchanged)
    }

    @Test func newFileAndEmptyRepositoryAreNotInHead() async throws {
        let repo = try TestRepository()
        let empty = try await GitHeadComparison.compare(
            reader: try await reader(repo), path: "a.md", current: "x\n")
        #expect(empty == .notInHead)
        try repo.commit(["b.md": "b\n"], message: "first")
        let untracked = try await GitHeadComparison.compare(
            reader: try await reader(repo), path: "new.md", current: "x\n")
        #expect(untracked == .notInHead)
    }

    @Test func vaultInSubfolderComparesItsOwnPath() async throws {
        let repo = try TestRepository()
        try repo.commit(["Vault/a.md": "head\n"], message: "first")
        let result = try await GitHeadComparison.compare(
            reader: try await reader(repo, vault: "Vault"), path: "a.md", current: "now\n")
        #expect(result == .differs(headText: "head\n"))
    }

    @Test func binaryAndBigFilesAreNotCompared() async throws {
        let repo = try TestRepository()
        try repo.writeData("bin.md", Data([0xFF, 0xFE, 0x00, 0x80]))
        try repo.stage(["bin.md"])
        try repo.write("big.md", String(repeating: "x", count: 5_000))
        try repo.stage(["big.md"])
        try repo.commit([:], message: "first")
        let git = try await reader(repo)
        #expect(try await GitHeadComparison.compare(reader: git, path: "bin.md", current: "x") == .notText)
        #expect(
            try await GitHeadComparison.compare(reader: git, path: "big.md", current: "x", maxBytes: 100) == .tooLarge)
    }

    // MARK: - Text of a commit

    @Test func commitTextFollowsTheHistory() async throws {
        let repo = try TestRepository()
        try repo.commit(["a.md": "v1\n"], message: "first")
        let first = try repo.headCommit()
        try repo.commit(["a.md": "v2\n"], message: "second")
        let git = try await reader(repo)
        let commits = try await git.history(of: "a.md", limit: 10)
        #expect(commits.map(\.summary) == ["second", "first"])
        #expect(try await GitVersionText.load(reader: git, path: "a.md", commit: first) == .text("v1\n"))
        #expect(try await GitVersionText.load(reader: git, path: "other.md", commit: first) == .missing)
    }
}
