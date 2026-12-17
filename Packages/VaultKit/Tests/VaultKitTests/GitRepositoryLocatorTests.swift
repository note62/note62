import Foundation
import Testing

@testable import VaultKit

@Suite struct GitRepositoryLocatorTests {
    private func makeTree() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("git-locator-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root.standardizedFileURL
    }

    private func folder(_ path: String, in root: URL) throws -> URL {
        let url = root.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// The path of the repository found, compared as text (a folder URL may or may not end with a slash).
    private func found(_ vault: URL, in ceiling: URL) -> String? {
        GitRepositoryLocator.repositoryRoot(containing: vault, ceiling: ceiling)?.path
    }

    @Test func theVaultThatIsTheRepository() throws {
        let root = try makeTree()
        defer { try? FileManager.default.removeItem(at: root) }
        _ = try folder("vault/.git", in: root)
        let vault = root.appendingPathComponent("vault")
        #expect(found(vault, in: root) == vault.path)
    }

    @Test func theVaultInASubfolderOfARepository() throws {
        let root = try makeTree()
        defer { try? FileManager.default.removeItem(at: root) }
        _ = try folder("repo/.git", in: root)
        let vault = try folder("repo/docs/notes", in: root)
        #expect(found(vault, in: root) == root.appendingPathComponent("repo").path)
    }

    @Test func aGitFileMarksAWorktree() throws {
        let root = try makeTree()
        defer { try? FileManager.default.removeItem(at: root) }
        let worktree = try folder("worktree", in: root)
        try Data("gitdir: ../elsewhere/.git/worktrees/w\n".utf8).write(to: worktree.appendingPathComponent(".git"))
        let vault = try folder("worktree/notes", in: root)
        #expect(found(vault, in: root) == worktree.path)
    }

    @Test func noRepository() throws {
        let root = try makeTree()
        defer { try? FileManager.default.removeItem(at: root) }
        let vault = try folder("a/b/vault", in: root)
        #expect(found(vault, in: root) == nil)
    }

    @Test func theCeilingItselfIsLookedAt() throws {
        let root = try makeTree()
        defer { try? FileManager.default.removeItem(at: root) }
        _ = try folder(".git", in: root)
        let vault = try folder("vault", in: root)
        #expect(found(vault, in: root) == root.path)
    }

    @Test func aBrokenLinkNamedGitCounts() throws {
        let root = try makeTree()
        defer { try? FileManager.default.removeItem(at: root) }
        let vault = try folder("vault", in: root)
        try FileManager.default.createSymbolicLink(
            atPath: vault.appendingPathComponent(".git").path, withDestinationPath: "/nonexistent-target")
        #expect(found(vault, in: root) == vault.path)
    }

    @Test func theContentOfGitIsNeverRead() throws {
        let root = try makeTree()
        defer { try? FileManager.default.removeItem(at: root) }
        let vault = try folder("vault", in: root)
        let git = vault.appendingPathComponent(".git")
        try Data("x".utf8).write(to: git)
        // A file nobody may read is still found: only its name matters.
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: git.path)
        #expect(found(vault, in: root) == vault.path)
    }
}
