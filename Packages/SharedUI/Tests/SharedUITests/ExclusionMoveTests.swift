import AgentKit
import Foundation
import Testing
import VaultKit

@testable import SharedUI

/// The excluded folders follow a rename or a move in the app (#1256, docs/08 "Soukromí").
@MainActor
@Suite struct ExclusionMoveTests {
    private let scratch = TestDefaults("note62-exclusion-moves")
    private var defaults: UserDefaults { scratch.defaults }

    private func model() -> AgentSettingsModel {
        AgentSettingsModel(store: UserDefaultsAgentSettingsStore(defaults: defaults), secrets: InMemorySecretStore())
    }

    private func vaultFolder() throws -> TempFolder {
        let folder = try TempFolder()
        try folder.write("Work/Private/Note.md", "# Synthetic\n")
        try folder.write("Public.md", "# Public\n")
        return folder
    }

    private func session(_ folder: TempFolder) async throws -> VaultSession {
        let vault = try Vault.open(at: folder.url)
        let indexFolder = folder.url.deletingLastPathComponent().appendingPathComponent("index-" + UUID().uuidString)
        let session = VaultSession(
            vault: vault, watcherBackend: .polling(interval: 0.1), indexLocation: .directory(indexFolder),
            dayNotifications: NotificationCenter(), preferences: defaults)
        await session.start()
        await session.waitForIndex()
        return session
    }

    private func refactor(_ session: VaultSession, _ request: RefactorRequest) async throws {
        let preview = try await session.planRefactor(request)
        _ = try await session.applyRefactor(preview)
    }

    /// Both lists exclude `Work/Private`.
    private func exclude(_ settings: AgentSettingsModel, in session: VaultSession) {
        _ = settings.addExcludedFolder("Work/Private", for: session.vault.id)
        SpotlightSettingsStore.update({ $0.exclude(folder: "Work/Private") }, in: defaults)
    }

    private func expectLeftOut(_ path: String, _ settings: AgentSettingsModel, in session: VaultSession) {
        let excluded = settings.settings(for: session.vault.id).excludedFolders
        let agent = AgentNoteAccess(vault: session.vault, excludedFolders: excluded)
        #expect(!agent.canUse(path), "agent list: \(excluded)")
        let spotlight = SpotlightSettingsStore.load(defaults)
        #expect(
            !SpotlightPlanner.isIndexable(path: path, lockedFolders: [], settings: spotlight),
            "Spotlight list: \(spotlight.excludedFolders)")
        #expect(!BadgeSources.access(vault: session.vault, preferences: defaults).canUse(path))
    }

    @Test func aRenamedExcludedFolderStaysExcluded() async throws {
        let folder = try vaultFolder()
        let session = try await session(folder)
        defer { session.stop() }
        let settings = model()
        exclude(settings, in: session)

        try await refactor(session, .rename(path: "Work/Private", name: "Hidden"))

        #expect(settings.settings(for: session.vault.id).excludedFolders == ["Work/Hidden"])
        expectLeftOut("Work/Hidden/Note.md", settings, in: session)
        // The list of Spotlight is shared by the vaults: the old path stays.
        #expect(SpotlightSettingsStore.load(defaults).excludedFolders == ["Work/Hidden", "Work/Private"])
        #expect(settings.movingExclusions.isEmpty)
    }

    @Test func aMovedParentTakesTheExclusionAlongAndUndoBringsItBack() async throws {
        let folder = try vaultFolder()
        try folder.write("Archive/Old.md", "# Old\n")
        let session = try await session(folder)
        defer { session.stop() }
        let settings = model()
        exclude(settings, in: session)

        try await refactor(session, .move(path: "Work", folder: "Archive"))
        #expect(settings.settings(for: session.vault.id).excludedFolders == ["Archive/Work/Private"])
        expectLeftOut("Archive/Work/Private/Note.md", settings, in: session)

        try await session.undoLastRefactor()
        #expect(settings.settings(for: session.vault.id).excludedFolders == ["Work/Private"])
        expectLeftOut("Work/Private/Note.md", settings, in: session)
        // Another vault may count on the new path by now: the list of Spotlight only grows.
        #expect(SpotlightSettingsStore.load(defaults).excludedFolders == ["Archive/Work/Private", "Work/Private"])
    }

    @Test func anUndoInOneVaultKeepsTheNewPathTheOtherVaultMovedToo() async throws {
        let first = try vaultFolder()
        let second = try vaultFolder()
        let session = try await session(first)
        let other = try await self.session(second)
        defer {
            session.stop()
            other.stop()
        }
        let settings = model()
        exclude(settings, in: session)
        exclude(settings, in: other)

        try await refactor(session, .rename(path: "Work/Private", name: "Hidden"))
        try await refactor(other, .rename(path: "Work/Private", name: "Hidden"))
        try await session.undoLastRefactor()

        expectLeftOut("Work/Hidden/Note.md", settings, in: other)
        expectLeftOut("Work/Private/Note.md", settings, in: session)
    }

    @Test func aMoveCanBeUndoneWhenItAddedTheMissingBlock() async throws {
        let folder = try vaultFolder()
        let original = "See [note](Work/Private/Note.md).\n"
        try folder.write("AGENTS.md", original)
        let session = try await session(folder)
        defer { session.stop() }
        let settings = model()
        exclude(settings, in: session)

        try await refactor(session, .rename(path: "Work/Private", name: "Hidden"))
        #expect(try session.vault.readNote(at: "AGENTS.md").contains("- `Work/Hidden`"))

        try await session.undoLastRefactor()
        let undone = try session.vault.readNote(at: "AGENTS.md")
        #expect(undone.hasPrefix(original))
        #expect(undone.contains("- `Work/Private`"))
    }

    @Test func theOldPathStaysWhileAnotherFolderIsLeftOutByIt() {
        let move = ExclusionMove(agent: [.init(old: "private", new: "Hidden")], agentBefore: ["private"])
        func settled(stillCovers: Bool) -> [String] {
            ExclusionMove.settled(
                ["private", "Hidden"], move: move, moved: true, isFolder: { _ in true },
                stillCovers: { _ in stillCovers })
        }

        #expect(settled(stillCovers: true) == ["private", "Hidden"])
        #expect(settled(stillCovers: false) == ["Hidden"])
    }

    @Test func aFolderIsFoundWhateverItsCase() throws {
        let folder = try vaultFolder()

        #expect(ExclusionMove.hasFolder(matching: "work/PRIVATE", under: folder.url))
        #expect(!ExclusionMove.hasFolder(matching: "Work/Hidden", under: folder.url))
        #expect(!ExclusionMove.hasFolder(matching: "Public.md", under: folder.url))
    }

    /// The new path is excluded while the folder is still at the old one.
    @Test func theNewPathIsExcludedBeforeTheFilesMove() async throws {
        let folder = try vaultFolder()
        let session = try await session(folder)
        defer { session.stop() }
        let settings = model()
        exclude(settings, in: session)
        let seen = Seen()
        let id = session.vault.id
        let root = folder.url
        let store = UserDefaultsAgentSettingsStore(defaults: defaults)
        let observer = NotificationCenter.default.addObserver(
            forName: .excludedFoldersDidMove, object: nil, queue: nil
        ) { note in
            guard note.object as? UUID == id, note.userInfo?["moving"] as? Bool == true else { return }
            seen.folders = store.loadOverride(for: id)?.excludedFolders ?? []
            seen.moved = FileManager.default.fileExists(atPath: root.appendingPathComponent("Work/Hidden").path)
        }
        defer { NotificationCenter.default.removeObserver(observer) }

        try await refactor(session, .rename(path: "Work/Private", name: "Hidden"))

        #expect(seen.folders == ["Work/Private", "Work/Hidden"])
        #expect(seen.moved == false)
    }

    @Test(arguments: [false, true]) func anotherVaultKeepsItsExclusion(globalList: Bool) async throws {
        let first = try vaultFolder()
        let second = try vaultFolder()
        let session = try await session(first)
        let other = try await self.session(second)
        defer {
            session.stop()
            other.stop()
        }
        let settings = model()
        if globalList {
            // Before the vaults got settings of their own, one list applies to all of them.
            _ = settings.addExcludedFolder("Work/Private")
            SpotlightSettingsStore.update({ $0.exclude(folder: "Work/Private") }, in: defaults)
        } else {
            exclude(settings, in: session)
            exclude(settings, in: other)
        }

        try await refactor(session, .rename(path: "Work/Private", name: "Hidden"))

        expectLeftOut("Work/Hidden/Note.md", settings, in: session)
        expectLeftOut("Work/Private/Note.md", settings, in: other)
        #expect(settings.settings(for: other.vault.id).excludedFolders == ["Work/Private"])
    }

    @Test func theBlockOfAgentsNamesTheNewPathAndTheMoveCanStillBeUndone() async throws {
        let folder = try vaultFolder()
        // A link from `AGENTS.md` makes the move rewrite the file the block is in.
        let block = ExcludedFoldersBlock.block(folders: ["Work/Private"])
        let original = "See [note](Work/Private/Note.md).\n\n" + block + "\n"
        try folder.write("AGENTS.md", original)
        let session = try await session(folder)
        defer { session.stop() }
        let settings = model()
        exclude(settings, in: session)

        try await refactor(session, .rename(path: "Work/Private", name: "Hidden"))
        let renamed = try session.vault.readNote(at: "AGENTS.md")
        #expect(renamed.contains("- `Work/Hidden`"))
        #expect(!renamed.contains("- `Work/Private`"))
        #expect(renamed.contains("(Work/Hidden/Note.md)"))

        try await session.undoLastRefactor()
        #expect(try session.vault.readNote(at: "AGENTS.md") == original)
    }

    @Test func aMoveThatFailsLeavesTheListsAsTheyWere() async throws {
        let folder = try vaultFolder()
        let session = try await session(folder)
        defer { session.stop() }
        let settings = model()
        exclude(settings, in: session)
        let preview = try await session.planRefactor(.rename(path: "Work/Private", name: "Hidden"))
        // The destination appears between the preview and the move.
        try folder.write("Work/Hidden/Other.md", "# Other\n")

        await #expect(throws: (any Error).self) { _ = try await session.applyRefactor(preview) }

        // Both folders are there: in doubt both paths stay excluded.
        expectLeftOut("Work/Private/Note.md", settings, in: session)
        expectLeftOut("Work/Hidden/Other.md", settings, in: session)
    }

    @Test func foldersAreMatchedWithoutRegardToCase() {
        let entries = ExclusionMove.entries(
            of: ["work/private/sub", "Workshop", "Other"], by: [(from: "Work", to: "Archive/Work")])
        #expect(entries == [ExclusionMove.Entry(old: "work/private/sub", new: "Archive/Work/private/sub")])
    }

    private final class Seen: @unchecked Sendable {
        var folders: [String] = []
        var moved: Bool?
    }
}
