import Foundation
import Testing

@testable import GitKit

@MainActor
private final class FakeAccess: GitAccessStoring {
    var opened: [URL] = []
    var closed = 0
    var saved: [(folder: URL, vault: URL)] = []
    var declined = false

    func openGrant(forVault vault: URL) { opened.append(vault) }
    func closeGrant() { closed += 1 }
    func saveGrant(_ folder: URL, forVault vault: URL) { saved.append((folder, vault)) }
    func isDeclined(forVault vault: URL) -> Bool { declined }
    func setDeclined(forVault vault: URL) { declined = true }
}

/// A locator that cannot read the repository (a parent folder outside the sandbox grant).
private struct BlindLocator: GitRepositoryLocating {
    func repository(forVault vault: URL) async -> (any GitStateReading)? { nil }
}

/// Looks the repository up slowly, so that a test can switch the vault in the middle.
private struct SlowLocator: GitRepositoryLocating {
    func repository(forVault vault: URL) async -> (any GitStateReading)? {
        try? await Task.sleep(for: .milliseconds(300))
        return await LibGit2Locator().repository(forVault: vault)
    }
}

@Suite("GitKit: state model of a window")
@MainActor
struct GitStateModelTests {
    @Test func followsTheRepositoryOfTheVault() async throws {
        let repo = try TestRepository(branch: "main")
        try repo.commit(["Vault/a.md": "a\n"], message: "first")
        let model = GitStateModel()
        model.attach(vault: repo.root.appendingPathComponent("Vault"))
        await model.refresh()
        #expect(model.availability == .available)
        #expect(model.snapshot?.head == .branch("main"))
        #expect(model.snapshot?.counts.isClean == true)

        try repo.write("Vault/a.md", "changed\n")
        await model.refresh()
        #expect(model.snapshot?.mark(forFile: "a.md") == .modified)
    }

    @Test func folderOutsideAnyRepositoryShowsNothing() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("gitkit-model-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let model = GitStateModel()
        model.attach(vault: folder)
        await model.refresh()
        #expect(model.availability == .noRepository)
        #expect(model.snapshot == nil)
    }

    @Test func unreadableParentRepositoryAsksOnceForAccess() async throws {
        let repo = try TestRepository()
        try repo.commit(["Vault/a.md": "a\n"], message: "first")
        let vault = repo.root.appendingPathComponent("Vault")
        let access = FakeAccess()
        let model = GitStateModel(locator: BlindLocator(), access: access)
        model.attach(vault: vault)
        #expect(access.opened == [vault])
        await model.refresh()
        #expect(model.availability == .needsAccess(folder: repo.root.standardizedFileURL))

        // Refusing switches Git off for the vault, and a later refresh does not ask again.
        model.declineAccess()
        await model.refresh()
        #expect(model.availability == .noRepository)
    }

    @Test func grantedAccessIsSavedAndRead() async throws {
        let repo = try TestRepository(branch: "dev")
        try repo.commit(["Vault/a.md": "a\n"], message: "first")
        let vault = repo.root.appendingPathComponent("Vault")
        let access = FakeAccess()
        let model = GitStateModel(access: access)
        model.attach(vault: vault)
        await model.grantAccess(folder: repo.root)
        #expect(access.saved.count == 1)
        #expect(model.snapshot?.head == .branch("dev"))
    }

    @Test func folderThatDoesNotHoldTheVaultIsNotAGrant() async throws {
        let repo = try TestRepository()
        try repo.commit(["Vault/a.md": "a\n"], message: "first")
        let other = try TestRepository()
        let access = FakeAccess()
        let model = GitStateModel(locator: BlindLocator(), access: access)
        model.attach(vault: repo.root.appendingPathComponent("Vault"))
        await model.grantAccess(folder: other.root)
        #expect(access.saved.isEmpty)
    }

    @Test func repositoryFoundForAnOldVaultIsNotKept() async throws {
        let repoA = try TestRepository(branch: "a")
        try repoA.commit(["x.md": "x\n"], message: "first")
        let repoB = try TestRepository(branch: "b")
        try repoB.commit(["y.md": "y\n"], message: "first")
        let model = GitStateModel(locator: SlowLocator())
        model.attach(vault: repoA.root)
        let slow = Task { await model.refresh() }
        try await Task.sleep(for: .milliseconds(50))
        // The window switches to another vault while the first one is still being looked up.
        model.attach(vault: repoB.root)
        await slow.value
        await model.refresh()
        #expect(model.snapshot?.head == .branch("b"))
    }

    @Test func detachEndsTheAccessAndForgetsTheState() async throws {
        let repo = try TestRepository()
        try repo.commit(["a.md": "a\n"], message: "first")
        let access = FakeAccess()
        let model = GitStateModel(access: access)
        model.attach(vault: repo.root)
        await model.refresh()
        model.detach()
        #expect(access.closed >= 1)
        #expect(model.snapshot == nil)
        #expect(model.availability == .unknown)
    }

    @Test func parentFolderWithGitIsFoundByExistenceOnly() throws {
        let repo = try TestRepository()
        try repo.commit(["Vault/Deep/a.md": "a\n"], message: "first")
        let found = GitRepositoryFolder.above(vault: repo.root.appendingPathComponent("Vault/Deep"))
        #expect(found?.standardizedFileURL == repo.root.standardizedFileURL)
        // The vault that is the root itself has no repository above it (the temp folder lies in none).
        #expect(GitRepositoryFolder.above(vault: repo.root) == nil)
    }
}
