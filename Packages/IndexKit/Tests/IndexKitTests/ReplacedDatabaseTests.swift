import Foundation
import TasksKit
import Testing
import VaultKit

@testable import IndexKit

struct ReplacedDatabaseTests {
    /// A second open of the same directory must not delete the database under the first one.
    @Test func openingTwiceSharesOneInstance() async throws {
        let env = try TestVault()
        let first = try env.openIndex()
        try env.write("a.md", "# A\n")
        try await VaultIndexer(vault: env.vault, index: first).sync()
        let second = try env.openIndex()
        #expect(first === second)
        #expect(!second.isReplacedOnDisk)
        #expect(try await second.stats().notes == 1)
    }

    /// The index is shared by the windows of one vault; the Archive role is read from a window that is still open,
    /// not from the first one, which stops following the role when it closes.
    @Test func theArchiveRoleFollowsTheWindowThatIsStillOpen() async throws {
        let env = try TestVault()
        try env.write("Archive/old.md", "- [ ] Archivní úkol @2026-12-11\n")
        try env.write("Notes/live.md", "- [ ] Živý úkol @2026-12-11\n")
        var first: Vault? = try Vault.open(at: env.root)
        let shared = try VaultIndex.open(vault: try #require(first), directory: env.indexDirectory)
        let second = try Vault.open(at: env.root)
        let again = try VaultIndex.open(vault: second, directory: env.indexDirectory)
        #expect(shared === again)
        try await VaultIndexer(vault: second, index: shared).sync()
        let context = TaskViewContext(today: try #require(TaskDate("2026-12-11")))
        #expect(try await shared.taskCounts(context: context).today == 2)
        first = nil  // the first window is closed
        try second.setFolderRole(.archive, to: "Archive")
        #expect(try await shared.taskCounts(context: context).today == 1)
    }

    /// Two windows of one vault share the index and the roles: the Archive role set in the earlier window is read at
    /// once by the index, whichever window opened it last.
    @Test func theArchiveRoleChangedInTheEarlierWindowShowsAtOnce() async throws {
        let env = try TestVault()
        try env.write("Archive/old.md", "- [ ] Archivní úkol @2026-12-11\n")
        try env.write("Notes/live.md", "- [ ] Živý úkol @2026-12-11\n")
        let first = try Vault.open(at: env.root)
        let shared = try VaultIndex.open(vault: first, directory: env.indexDirectory)
        let second = try Vault.open(at: env.root)
        _ = try VaultIndex.open(vault: second, directory: env.indexDirectory)
        try await VaultIndexer(vault: first, index: shared).sync()
        let context = TaskViewContext(today: try #require(TaskDate("2026-12-11")))
        #expect(try await shared.taskCounts(context: context).today == 2)
        try first.setFolderRole(.archive, to: "Archive")
        #expect(second.folderRoles[.archive] == "Archive")
        #expect(try await shared.taskCounts(context: context).today == 1)
        try first.setFolderRole(.archive, to: nil)
        #expect(try await shared.taskCounts(context: context).today == 2)
    }

    /// The CLI keeps only the index: the vault it was opened with is gone before the first query, and the archive
    /// is still left out.
    @Test func anIndexThatOutlivesItsVaultStillLeavesTheArchiveOut() async throws {
        let base = URL(fileURLWithPath: NSTemporaryDirectory()).resolvingSymlinksInPath()
            .appendingPathComponent("indexkit-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: base) }
        let root = base.appendingPathComponent("vault", isDirectory: true)
        for (path, text) in [
            ("Archive/old.md", "- [ ] Archivní úkol @2026-12-11\n"), ("Notes/live.md", "- [ ] Živý úkol @2026-12-11\n"),
        ] {
            let url = root.appendingPathComponent(path)
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url)
        }
        let index = try await Self.indexWithoutKeepingTheVault(
            root: root, directory: base.appendingPathComponent("index"))
        let context = TaskViewContext(today: try #require(TaskDate("2026-12-11")))
        #expect(try await index.taskCounts(context: context).today == 1)
    }

    private static func indexWithoutKeepingTheVault(root: URL, directory: URL) async throws -> VaultIndex {
        let vault = try Vault.open(at: root)
        try vault.setFolderRole(.archive, to: "Archive")
        let index = try VaultIndex.open(vault: vault, directory: directory)
        try await VaultIndexer(vault: vault, index: index).sync()
        return index
    }

    /// The open index of one vault is never handed to another vault that names the same directory.
    @Test func theOpenIndexOfAnotherVaultIsNotShared() async throws {
        let env = try TestVault()
        let other = try TestVault()
        let first = try env.openIndex()
        #expect(throws: IndexError.self) {
            try VaultIndex.open(vault: other.vault, directory: env.indexDirectory)
        }
        withExtendedLifetime(first) {}
    }

    @Test func aDatabaseThatWasDeletedAndCreatedAgainIsReplaced() async throws {
        let env = try TestVault()
        let first = try env.openIndex()
        try env.write("a.md", "# A\n")
        try await VaultIndexer(vault: env.vault, index: first).sync()
        #expect(!first.isReplacedOnDisk)

        for suffix in ["", "-wal", "-shm"] {
            try? FileManager.default.removeItem(atPath: first.databaseURL.path + suffix)
        }
        #expect(first.isReplacedOnDisk)  // gone
        let second = try env.openIndex()
        #expect(first !== second)  // a replaced instance is not handed out again
        #expect(first.isReplacedOnDisk)
        #expect(!second.isReplacedOnDisk)
        #expect(try await second.stats().notes == 0)
        try await VaultIndexer(vault: env.vault, index: second).sync()
        #expect(try await second.stats().notes == 1)
    }

    @Test func aClosedIndexFailsToRead() async throws {
        let env = try TestVault()
        let index = try env.openIndex()
        try index.close()
        await #expect(throws: IndexError.self) { _ = try await index.stats() }
    }
}
