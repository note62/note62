import Foundation
import SyncKit
import Testing
import VaultKit

@testable import SharedUI

/// The versions of a note follow it when the user renames or moves the note or its folder (#692).
@MainActor
@Suite struct HistoryMovesTests {
    private struct Setup {
        let folder: TempFolder
        let support: TempFolder
        let session: VaultSession
        let history: StoredVersionHistory
    }

    private func setup(_ files: [String: String]) async throws -> Setup {
        let folder = try TempFolder()
        for (path, text) in files { try folder.write(path, text) }
        let support = try TempFolder()
        let vault = try Vault.open(at: folder.url)
        let directory = VaultSupportFolders.history(applicationSupport: support.url, vaultID: vault.id)
        let indexFolder = folder.url.deletingLastPathComponent().appendingPathComponent("index-" + UUID().uuidString)
        let session = VaultSession(
            vault: vault, watcherBackend: .polling(interval: 0.1), indexLocation: .directory(indexFolder),
            versionHistoryDirectory: directory, dayNotifications: NotificationCenter())
        await session.start()
        await session.waitForIndex()
        let history = SharedVersionHistories.history(directory: directory, deviceName: "test")
        return Setup(folder: folder, support: support, session: session, history: history)
    }

    private func keep(_ setup: Setup, _ path: String, _ text: String = "old") async throws {
        _ = try await AgentVaultHistory(
            directory: VaultSupportFolders.history(
                applicationSupport: setup.support.url, vaultID: setup.session.vault.id)
        ).preserve(path: path, data: Data(text.utf8), tool: "edit_note", protecting: [])
    }

    private func refactor(_ setup: Setup, _ request: RefactorRequest) async throws {
        let preview = try await setup.session.planRefactor(request)
        _ = try await setup.session.applyRefactor(preview)
        await setup.session.versionHistoryMove?.value
    }

    @Test func renamingANoteMovesItsVersions() async throws {
        let setup = try await setup(["A.md": "# A\n"])
        defer { setup.session.stop() }
        try await keep(setup, "A.md")
        try await refactor(setup, .rename(path: "A.md", name: "B"))
        #expect(try await setup.history.paths() == ["B.md"])
    }

    @Test func movingANoteToAnotherFolderMovesItsVersions() async throws {
        let setup = try await setup(["A.md": "# A\n", "Dir/B.md": "# B\n"])
        defer { setup.session.stop() }
        try await keep(setup, "A.md")
        try await refactor(setup, .move(path: "A.md", folder: "Dir"))
        #expect(try await setup.history.paths() == ["Dir/A.md"])
    }

    @Test func renamingAFolderMovesTheVersionsOfEveryNoteInIt() async throws {
        let setup = try await setup(["Old/A.md": "# A\n", "Old/Sub/B.md": "# B\n", "Older.md": "# C\n"])
        defer { setup.session.stop() }
        try await keep(setup, "Old/A.md")
        try await keep(setup, "Old/Sub/B.md")
        try await keep(setup, "Older.md")
        try await refactor(setup, .rename(path: "Old", name: "New"))
        #expect(try await setup.history.paths() == ["New/A.md", "New/Sub/B.md", "Older.md"])
    }

    @Test func movingBackGivesTheVersionsTheirFirstPath() async throws {
        let setup = try await setup(["A.md": "# A\n", "Dir/B.md": "# B\n"])
        defer { setup.session.stop() }
        try await keep(setup, "A.md")
        try await refactor(setup, .move(path: "A.md", folder: "Dir"))
        try await refactor(setup, .move(path: "Dir/A.md", folder: ""))
        #expect(try await setup.history.paths() == ["A.md"])
    }

    @Test func versionsOfADeletedNoteAtTheTargetPathStayWithTheMovedOnes() async throws {
        let setup = try await setup(["A.md": "# A\n"])
        defer { setup.session.stop() }
        try await keep(setup, "A.md", "of A")
        try await keep(setup, "B.md", "of an earlier B that is gone")
        try await refactor(setup, .rename(path: "A.md", name: "B"))
        #expect(try await setup.history.versions(of: "B.md").count == 2)
    }

    @Test func lockingAMovedNoteForgetsTheAgentVersionsUnderItsNewPath() async throws {
        let setup = try await setup(["A.md": "# A\n", "Dir/B.md": "# B\n"])
        defer { setup.session.stop() }
        try await keep(setup, "A.md", "agent")
        try await setup.history.preserve(path: "A.md", data: Data("sync".utf8), reason: .replacedByRemote)
        try await refactor(setup, .move(path: "A.md", folder: "Dir"))
        let agent = AgentVaultHistory(
            directory: VaultSupportFolders.history(
                applicationSupport: setup.support.url, vaultID: setup.session.vault.id))
        await agent.forgetAgentVersions(of: ["Dir/A.md"])
        // The agent's version is gone, the one of the synchronization stays (it seals that one itself).
        #expect(try await setup.history.versions(of: "Dir/A.md").map(\.reason) == [.replacedByRemote])
    }

    @Test func theNewPathOfAVersionFollowsLockedFilesAndFoldersAtOnce() {
        let newPath = HistoryMoves.newPath(after: [(from: "Old", to: "New/Old"), (from: "x.md", to: "y.md")])
        #expect(newPath("Old/a.md") == "New/Old/a.md")
        #expect(newPath("Old/a.md.n62lock") == "New/Old/a.md.n62lock")
        #expect(newPath("x.md.n62lock") == "y.md.n62lock")
        #expect(newPath("Older/a.md") == nil)
        #expect(newPath("z.md") == nil)
    }

    @Test func aFolderNamedLikeALockedFileDoesNotMoveWithItsNeighbour() {
        let newPath = HistoryMoves.newPath(after: [(from: "Docs", to: "Archive")])
        #expect(newPath("Docs/A.md") == "Archive/A.md")
        #expect(newPath("Docs.n62lock/Unmoved.md") == nil)
        #expect(newPath("Docs.n62lock") == "Archive.n62lock")
    }
}
