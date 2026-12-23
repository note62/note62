import Foundation
import SyncKit
import Testing
import VaultKit

@testable import SharedUI

/// The first synchronization of a vault that holds notes against a server that holds notes too: the service stops
/// and asks, then runs with the user's choice (#977).
@MainActor
@Suite struct SyncFirstDecisionTests {
    /// A vault with `Mine.md` and a server that already holds `Ideas.md` and its own `Shared.md`.
    private func joiningRig() async throws -> Rig {
        let rig = try await Rig(files: ["Mine.md": "# Mine\n", "Shared.md": "mac\n"])
        _ = await rig.backend.server.put("Ideas.md", "# Ideas\n")
        _ = await rig.backend.server.put("Shared.md", "server\n")
        return rig
    }

    private func notes(on server: InMemoryRemoteServer) async -> [String: String] {
        var result: [String: String] = [:]
        for path in await server.paths() where !path.hasPrefix(".note62/") { result[path] = await server.text(path) }
        return result
    }

    private func trashOrigins(_ vault: Vault) throws -> Set<String> {
        Set(try vault.listTrash().compactMap(\.origin))
    }

    /// The service of an app that shows the question (`SyncServices.firstSync` is `ask`).
    private func askingService(_ rig: Rig) -> SyncService {
        var services = rig.services
        services.firstSync = .ask
        return SyncService(vault: rig.vault, services: services)
    }

    private func pausedService(_ rig: Rig) async throws -> SyncService {
        let service = askingService(rig)
        service.start()
        #expect(await eventually { service.failure != nil })
        return service
    }

    @Test func theFirstRunAsksAndTransfersNothing() async throws {
        let rig = try await joiningRig()
        let service = try await pausedService(rig)

        #expect(service.failure?.kind == .firstSyncDecision)
        #expect(service.firstSyncQuestion == FirstSyncQuestion(localFiles: 2, remoteFiles: 2))
        #expect(service.failure?.retriesAutomatically == false)
        #expect(service.nextRun == nil)
        #expect(await notes(on: rig.backend.server) == ["Ideas.md": "# Ideas\n", "Shared.md": "server\n"])
        #expect(!rig.folder.exists("Ideas.md"))
        // "Sync Now" without a choice asks again.
        await service.syncNow()
        #expect(service.firstSyncQuestion != nil)
        #expect(await notes(on: rig.backend.server).count == 2)
        service.stop()
    }

    @Test func mergeTransfersBothSides() async throws {
        let rig = try await joiningRig()
        let service = try await pausedService(rig)

        await service.decideFirstSync(.merge)

        #expect(service.failure == nil && service.firstSyncQuestion == nil)
        let server = await notes(on: rig.backend.server)
        #expect(server["Mine.md"] == "# Mine\n" && server["Ideas.md"] == "# Ideas\n")
        #expect(rig.folder.exists("Ideas.md"))
        service.stop()
    }

    @Test func useTheServerMovesTheNotesOfThisMacToTheTrash() async throws {
        let rig = try await joiningRig()
        let service = try await pausedService(rig)

        await service.decideFirstSync(.useServer)

        #expect(service.failure == nil && service.firstSyncQuestion == nil)
        #expect(service.lastReport?.trashedForServer == ["Mine.md", "Shared.md"])
        #expect(try trashOrigins(rig.vault).isSuperset(of: ["Mine.md", "Shared.md"]))
        #expect(!rig.folder.exists("Mine.md"))
        let shared = try String(contentsOf: rig.folder.url.appendingPathComponent("Shared.md"), encoding: .utf8)
        #expect(shared == "server\n")
        #expect(await notes(on: rig.backend.server) == ["Ideas.md": "# Ideas\n", "Shared.md": "server\n"])
        service.stop()
    }

    @Test func useThisMacOverwritesTheServer() async throws {
        let rig = try await joiningRig()
        let service = try await pausedService(rig)

        await service.decideFirstSync(.useThisMac)

        #expect(service.failure == nil && service.firstSyncQuestion == nil)
        #expect(await notes(on: rig.backend.server) == ["Mine.md": "# Mine\n", "Shared.md": "mac\n"])
        #expect(service.lastReport?.deletedRemote == ["Ideas.md"])
        service.stop()
    }

    @Test func useThisMacPassesTheSafeguardWithTheConfirmationOfTheChoice() async throws {
        let rig = try await joiningRig()
        for number in 1...12 { _ = await rig.backend.server.put("Old/\(number).md", "old \(number)\n") }
        let service = try await pausedService(rig)

        await service.decideFirstSync(.useThisMac)

        #expect(service.failure == nil)
        #expect(await notes(on: rig.backend.server) == ["Mine.md": "# Mine\n", "Shared.md": "mac\n"])
        // The next runs are back to the safeguard: the confirmation was for this choice only.
        #expect(service.firstSync.choice == nil)
        service.stop()
    }

    /// What an app lends to the synchronization (`SyncServices.live`), with the server, the stores and the keys of
    /// the test in place of the real ones; what the app decides about the first run stays.
    private func appServices(_ rig: Rig, support: TempFolder) -> SyncServices {
        var services = SyncServices.live(
            applicationSupport: support.url, credentials: rig.stores, keys: InMemoryVaultKeyStore())
        services.accounts = rig.stores
        services.backend = rig.backend
        services.schedule = fastSchedule
        return services
    }

    /// The background refresh of iOS: a model of its own opens the vault used last and lets the service run once.
    @Test func aBackgroundRunOfTheAppDecidesNothing() async throws {
        let rig = try await joiningRig()
        let support = try TempFolder()
        let (store, bookmarks, defaults) = (InMemoryVaultStore(), FakeBookmarks(), TestDefaults())
        let services = appServices(rig, support: support)
        func model() -> AppModel {
            AppModel(
                store: store, bookmarks: bookmarks.service, welcomeNote: { WelcomeNote(fileName: "w.md", text: "w") },
                watcherBackend: .polling(interval: 0.1), indexLocation: .none, syncServices: services,
                applicationSupport: support.url, defaults: defaults.defaults)
        }
        let foreground = model()
        await foreground.open(folder: rig.folder.url)
        #expect(await eventually { foreground.session?.sync?.firstSyncQuestion != nil })
        foreground.shutdown()

        let background = model()
        await background.restoreLastVault()
        let service = try #require(background.session?.sync)
        await service.syncNow()

        #expect(service.failure?.kind == .firstSyncDecision)
        #expect(service.firstSyncQuestion == FirstSyncQuestion(localFiles: 2, remoteFiles: 2))
        #expect(service.nextRun == nil)
        #expect(await notes(on: rig.backend.server) == ["Ideas.md": "# Ideas\n", "Shared.md": "server\n"])
        #expect(!rig.folder.exists("Ideas.md"))
        #expect(try rig.vault.listTrash().isEmpty)
        background.shutdown()
    }

    @Test func anAccountThatAlreadySyncedIsNotAskedAgain() async throws {
        let rig = try await joiningRig()
        let first = try await pausedService(rig)
        await first.decideFirstSync(.merge)
        #expect(first.failure == nil)
        first.stop()

        _ = await rig.backend.server.put("Later.md", "# Later\n")
        try rig.folder.write("Also.md", "# Also\n")
        let restarted = askingService(rig)
        restarted.start()
        await restarted.syncNow()

        #expect(restarted.failure == nil && restarted.firstSyncQuestion == nil)
        #expect(rig.folder.exists("Later.md"))
        restarted.stop()
    }

    @Test func anAppThatDoesNotAskMergesAsBefore() async throws {
        let rig = try await joiningRig()
        let service = rig.service()
        service.start()
        #expect(await eventually { service.lastRun != nil })
        #expect(service.firstSyncQuestion == nil && service.failure == nil)
        #expect(await notes(on: rig.backend.server)["Mine.md"] == "# Mine\n")
        service.stop()
    }

    @Test func turningTheSynchronizationOffForgetsTheQuestion() async throws {
        let rig = try await joiningRig()
        let service = try await pausedService(rig)
        try service.applyEnabled(false)
        #expect(service.firstSyncQuestion == nil && service.failure == nil)
        service.stop()
    }

    @Test func theEncryptedJoinAsksTooAndTakesTheChoice() async throws {
        let server = InMemoryRemoteServer()
        let first = try EncryptionClient(server: server, files: ["Projects/plan.md": "# Plan\n"])
        first.service.start()
        _ = try await first.setUpEncryption()
        await first.service.syncNow()
        #expect(first.service.failure == nil)

        let second = try EncryptionClient(server: server, files: ["Mine.md": "# Mine\n"], firstSync: .ask)
        second.service.start()
        await second.join()
        await second.service.syncNow()
        #expect(second.service.failure?.kind == .firstSyncDecision)
        #expect(second.service.firstSyncQuestion == FirstSyncQuestion(localFiles: 1, remoteFiles: 1))
        #expect(second.text("Projects/plan.md") == nil)

        await second.service.decideFirstSync(.useServer)

        #expect(second.service.failure == nil)
        #expect(second.text("Projects/plan.md") == "# Plan\n")
        #expect(second.text("Mine.md") == nil)
        #expect(Set(try second.vault.listTrash().compactMap(\.origin)).contains("Mine.md"))
        await first.service.syncNow()
        #expect(first.text("Mine.md") == nil)
    }
}
