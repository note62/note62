import AgentKit
import Foundation
import Testing
import VaultKit

@testable import SharedUI

/// An excluded folder renamed or moved outside the app stays excluded (#1268, docs/08).
@MainActor
@Suite struct ExcludedOutsideTests {
    private let scratch = TestDefaults("note62-excluded-outside")
    private var defaults: UserDefaults { scratch.defaults }

    private struct Fixture {
        let folder: TempFolder
        let index: URL
    }

    private func fixture() throws -> Fixture {
        let folder = try TempFolder()
        try folder.write("Private/One.md", "# One\n")
        try folder.write("Private/Two.md", "# Two\n")
        try folder.write("Public.md", "# Public\n")
        let index = folder.url.deletingLastPathComponent().appendingPathComponent("index-" + UUID().uuidString)
        return Fixture(folder: folder, index: index)
    }

    private func open(_ fixture: Fixture) async throws -> VaultSession {
        let session = VaultSession(
            vault: try Vault.open(at: fixture.folder.url), watcherBackend: .polling(interval: 60),
            indexLocation: .directory(fixture.index), dayNotifications: NotificationCenter(), preferences: defaults)
        await session.start()
        await session.waitForIndex()
        return session
    }

    /// Opens the vault with `Private` excluded and remembered.
    private func excluding(_ fixture: Fixture) async throws -> VaultSession {
        let vault = try Vault.open(at: fixture.folder.url)
        var settings = AgentSettings.forNewVault
        settings.excludedFolders = ["Private"]
        UserDefaultsAgentSettingsStore(defaults: defaults).saveOverride(settings, for: vault.id)
        SpotlightSettingsStore.update({ $0.exclude(folder: "Private") }, in: defaults)
        return try await open(fixture)
    }

    private func list(_ session: VaultSession) -> [String] {
        UserDefaultsAgentSettingsStore(defaults: defaults).loadOverride(for: session.vault.id)?.excludedFolders ?? []
    }

    private func canUse(_ path: String, _ session: VaultSession) -> Bool {
        AgentNoteAccess(vault: session.vault, excludedFolders: list(session)).canUse(path)
    }

    private func move(_ from: String, _ to: String, in fixture: Fixture) throws {
        let target = fixture.folder.url.appendingPathComponent(to)
        try FileManager.default.createDirectory(
            at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: fixture.folder.url.appendingPathComponent(from), to: target)
    }

    @Test(arguments: ["Hidden", "Archive/Deep/Private"])
    func aFolderMovedWhileTheAppRunsIsExcludedAtOnceAndListedAfterTheChanges(to: String) async throws {
        let fixture = try fixture()
        let session = try await excluding(fixture)
        defer { session.stop() }

        try move("Private", to, in: fixture)
        // Before the watcher says anything.
        #expect(!canUse(to + "/One.md", session))
        #expect(canUse("Public.md", session))

        await session.handle([.subtreeChanged("")])
        #expect(list(session) == [to])
        #expect(!canUse(to + "/One.md", session))
        #expect(SpotlightSettingsStore.load(defaults).excludedFolders.contains(to))
    }

    /// `Private` and `private` on a volume that tells case apart: both went elsewhere at once.
    @Test func twoFoldersThatLeftOneListedPathAreBothListed() async throws {
        let fixture = try fixture()
        let session = try await excluding(fixture)
        defer { session.stop() }
        try fixture.folder.write("HiddenA/a.md", "a")
        try fixture.folder.write("HiddenB/b.md", "b")
        try FileManager.default.removeItem(at: fixture.folder.url.appendingPathComponent("Private"))

        session.follow([
            .init(from: "Private", to: "HiddenA", guessed: false),
            .init(from: "Private", to: "HiddenB", guessed: false),
        ])

        #expect(list(session) == ["HiddenA", "HiddenB"])
    }

    @Test func theReplacementOfTheOldNameIsRememberedToo() async throws {
        let fixture = try fixture()
        let session = try await excluding(fixture)
        defer { session.stop() }
        try move("Private", "Hidden", in: fixture)
        try fixture.folder.write("Private/New.md", "# New\n")
        await session.handle([.subtreeChanged("")])

        // Renamed before anything else says so.
        try move("Private", "Other", in: fixture)

        #expect(!canUse("Other/New.md", session))
    }

    @Test func aFolderMovedIntoAHiddenOneIsFollowed() async throws {
        let fixture = try fixture()
        let session = try await excluding(fixture)
        defer { session.stop() }

        try move("Private", ".Archive/Private", in: fixture)
        #expect(!canUse(".Archive/Private/One.md", session))

        await session.handle([.subtreeChanged("")])
        #expect(list(session) == [".Archive/Private"])
    }

    @Test func aFolderExcludedAgainIsRememberedAnew() async throws {
        let fixture = try fixture()
        let session = try await excluding(fixture)
        defer { session.stop() }
        let store = UserDefaultsAgentSettingsStore(defaults: defaults)
        var settings = AgentSettings.forNewVault
        settings.excludedFolders = []
        store.saveOverride(settings, for: session.vault.id)
        SpotlightSettingsStore.update({ $0.include(folder: "Private") }, in: defaults)
        try move("Private", "Public2", in: fixture)
        try fixture.folder.write("Private/New.md", "# New\n")
        settings.excludedFolders = ["Private"]
        store.saveOverride(settings, for: session.vault.id)

        try move("Private", "Secret", in: fixture)

        #expect(!canUse("Secret/New.md", session))
    }

    @Test func aFolderExcludedWhileTheAppRunsIsKnownAtOnce() async throws {
        let fixture = try fixture()
        let session = try await open(fixture)
        defer { session.stop() }
        var settings = AgentSettings.forNewVault
        settings.excludedFolders = ["Private"]
        UserDefaultsAgentSettingsStore(defaults: defaults).saveOverride(settings, for: session.vault.id)

        try move("Private", "Hidden", in: fixture)

        #expect(!canUse("Hidden/One.md", session))
    }

    @Test func aFolderRenamedWhileTheAppWasNotRunningIsExcludedAtOpen() async throws {
        let fixture = try fixture()
        try await excluding(fixture).stop()

        try move("Private", "Hidden", in: fixture)
        let session = try await open(fixture)
        defer { session.stop() }

        #expect(list(session) == ["Hidden"])
        #expect(!canUse("Hidden/One.md", session))
    }

    @Test func aFolderThatArrivesAsANewOneIsKnownByHalfOfItsFiles() async throws {
        let fixture = try fixture()
        let session = try await excluding(fixture)
        defer { session.stop() }

        // What a synchronization that deletes and downloads does with a rename.
        try FileManager.default.removeItem(at: fixture.folder.url.appendingPathComponent("Private"))
        try fixture.folder.write("Synced/One.md", "# Changed on the way\n")
        #expect(!canUse("Synced/One.md", session))

        await session.handle([.subtreeChanged("")])
        // A guess: the old path stays listed too.
        #expect(list(session) == ["Private", "Synced"])
    }

    @Test func aPartialMoveFollowsThePathAndANewFolderOfTheOldNameStaysExcluded() async throws {
        let fixture = try fixture()
        let session = try await excluding(fixture)
        defer { session.stop() }

        try move("Private/One.md", "Out/One.md", in: fixture)
        await session.handle([.subtreeChanged("")])
        #expect(list(session) == ["Private"])
        #expect(canUse("Out/One.md", session))

        try move("Private", "Hidden", in: fixture)
        try fixture.folder.write("Private/New.md", "# New\n")
        await session.handle([.subtreeChanged("")])
        #expect(!canUse("Hidden/Two.md", session))
        #expect(!canUse("Private/New.md", session))
    }

    @Test func aDeletedFolderBlocksNothingAndAFolderTakenOffTheListIsForgotten() async throws {
        let fixture = try fixture()
        let session = try await excluding(fixture)
        defer { session.stop() }
        let file = fixture.index.appendingPathComponent("excluded-folders.json")

        try FileManager.default.removeItem(at: fixture.folder.url.appendingPathComponent("Private"))
        try fixture.folder.write("Other/Three.md", "# Three\n")
        await session.handle([.subtreeChanged("")])
        #expect(canUse("Other/Three.md", session))
        #expect(canUse("Public.md", session))
        #expect(list(session) == ["Private"])

        var settings = AgentSettings.forNewVault
        settings.excludedFolders = []
        UserDefaultsAgentSettingsStore(defaults: defaults).saveOverride(settings, for: session.vault.id)
        SpotlightSettingsStore.update({ $0.include(folder: "Private") }, in: defaults)
        await session.handle([.changed("Public.md")])
        #expect(try String(contentsOf: file, encoding: .utf8) == "[]")
    }
}
