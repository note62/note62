import Foundation
import LockKit
import Testing

@testable import SharedUI

/// A system index for the moments around a change of protection: the first `index` call can wait for the test, and
/// the first `index` or `remove` call can fail (an `index` that fails has taken its items first).
actor ScriptedSpotlight: SpotlightIndexing {
    private let inner = MemorySpotlight()
    private var gate: CheckedContinuation<Void, Never>?
    private var holdsIndex: Bool
    private var failsIndex: Bool
    private var failsRemove: Bool
    private(set) var isWaiting = false

    struct Failure: Error {}

    init(holdsIndex: Bool = true, failsIndex: Bool = false, failsRemove: Bool = false) {
        self.holdsIndex = holdsIndex
        self.failsIndex = failsIndex
        self.failsRemove = failsRemove
    }

    func index(_ items: [SpotlightItem]) async throws {
        if holdsIndex {
            holdsIndex = false
            isWaiting = true
            await withCheckedContinuation { gate = $0 }
            isWaiting = false
        }
        try await inner.index(items)
        if failsIndex {
            failsIndex = false
            throw Failure()
        }
    }
    func remove(ids: [String]) async throws {
        if failsRemove {
            failsRemove = false
            throw Failure()
        }
        try await inner.remove(ids: ids)
    }
    func removeAll(vault: UUID) async throws { try await inner.removeAll(vault: vault) }
    func release() {
        gate?.resume()
        gate = nil
    }
    func holdNextIndex() { holdsIndex = true }
    func paths() async -> [String] { await inner.paths() }
}

/// What happens to a note while its entry is on its way to the system index (the read of the excerpt is before the
/// call, the call can wait): the entry must not stay when the note is protected, gone or moved by the time it lands.
@MainActor
@Suite struct SpotlightChangesWhilePublishingTests {
    private func vault() throws -> TempFolder {
        let folder = try TempFolder()
        try folder.write("Secret.md", "# Secret\n\nthe password is hunter2\n")
        try folder.write("Public.md", "# Public\n")
        try folder.write("Private/One.md", "# One\n\nhidden text\n")
        return folder
    }

    /// Starts a run that waits in the system index, lets `change` happen, optionally closes the window, then lets the
    /// run go.
    private func publish(
        _ folder: TempFolder, system: ScriptedSpotlight, closeWindow: Bool, change: () throws -> Void
    ) async throws {
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        let sync = SpotlightSynchronizer(indexer: system, settings: { SpotlightSettings() })
        let run = Task { await sync.sync(session) }
        #expect(await eventuallyQuery { await system.isWaiting })
        try change()
        if closeWindow { session.stop() }
        await system.release()
        await run.value
    }

    private func move(_ folder: TempFolder, _ from: String, _ to: String) throws {
        try FileManager.default.moveItem(
            at: folder.url.appendingPathComponent(from), to: folder.url.appendingPathComponent(to))
    }

    @Test(arguments: [true, false])
    func aLockedNoteLeavesNoEntryOnTheWay(closeWindow: Bool) async throws {
        let folder = try vault()
        let system = ScriptedSpotlight()
        try await publish(folder, system: system, closeWindow: closeWindow) {
            try move(folder, "Secret.md", "Secret.md." + LockedFile.pathExtension)
        }
        let paths = await system.paths()
        #expect(!paths.contains("Secret.md"))
        #expect(paths.contains("Public.md"))
    }

    @Test(arguments: [true, false])
    func aLockedFolderLeavesNoEntryOnTheWay(closeWindow: Bool) async throws {
        let folder = try vault()
        let system = ScriptedSpotlight()
        try await publish(folder, system: system, closeWindow: closeWindow) {
            try LockedFolderStorage(vaultRoot: folder.url).mark("Private")
        }
        let paths = await system.paths()
        #expect(!paths.contains("Private/One.md"))
        #expect(paths.contains("Public.md"))
    }

    @Test(arguments: [true, false])
    func aDeletedNoteLeavesNoEntryOnTheWay(closeWindow: Bool) async throws {
        let folder = try vault()
        let system = ScriptedSpotlight()
        try await publish(folder, system: system, closeWindow: closeWindow) {
            try FileManager.default.removeItem(at: folder.url.appendingPathComponent("Secret.md"))
        }
        #expect(await !system.paths().contains("Secret.md"))
    }

    @Test(arguments: [true, false])
    func aRenamedNoteLeavesNoOldEntry(
        closeWindow: Bool
    ) async throws {
        let folder = try vault()
        let system = ScriptedSpotlight()
        try await publish(folder, system: system, closeWindow: closeWindow) {
            try move(folder, "Secret.md", "Renamed.md")
        }
        #expect(await !system.paths().contains("Secret.md"))
    }

    @Test func aRefusedRemovalPurgesTheWholeVaultInsteadOfLeavingTheNote() async throws {
        let folder = try vault()
        let system = ScriptedSpotlight(failsRemove: true)
        try await publish(folder, system: system, closeWindow: true) {
            try move(folder, "Secret.md", "Secret.md." + LockedFile.pathExtension)
        }
        #expect(await system.paths().isEmpty)
    }

    @Test func aFailedPublishWhoseEffectIsUnknownPurgesTheVault() async throws {
        let folder = try vault()
        // The system took the entries and then reported a failure: nobody knows what it holds.
        let system = ScriptedSpotlight(failsIndex: true)
        try await publish(folder, system: system, closeWindow: true) {}
        #expect(await system.paths().isEmpty)
    }

    @Test func theNextRunAfterAPurgeIndexesTheVaultAgain() async throws {
        let folder = try vault()
        let system = ScriptedSpotlight(holdsIndex: false, failsIndex: true)
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        let sync = SpotlightSynchronizer(indexer: system, settings: { SpotlightSettings() })
        await sync.sync(session)
        #expect(await system.paths().isEmpty)
        await sync.sync(session)
        #expect(await system.paths().contains("Public.md"))
    }

    /// A vault indexed in an earlier run, then a second run that waits in the system index.
    private func indexedThenPublishing(
        _ folder: TempFolder, system: ScriptedSpotlight, sync: SpotlightSynchronizer, session: VaultSession
    ) async throws -> Task<Void, Never> {
        let first = Task { await sync.sync(session) }
        #expect(await eventuallyQuery { await system.isWaiting })
        await system.release()
        await first.value
        #expect(await system.paths().contains("Secret.md"))
        try folder.write("New.md", "# New\n")
        let revision = session.indexRevision
        #expect(await eventually { session.indexRevision > revision })
        await system.holdNextIndex()
        let second = Task { await sync.sync(session) }
        #expect(await eventuallyQuery { await system.isWaiting })
        return second
    }

    @Test(arguments: [true, false])
    func aNoteIndexedEarlierAndLockedDuringALaterRunDoesNotStay(closeWindow: Bool) async throws {
        let folder = try vault()
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        let system = ScriptedSpotlight()
        let sync = SpotlightSynchronizer(indexer: system, settings: { SpotlightSettings() })
        let second = try await indexedThenPublishing(folder, system: system, sync: sync, session: session)
        try move(folder, "Secret.md", "Secret.md." + LockedFile.pathExtension)
        try LockedFolderStorage(vaultRoot: folder.url).mark("Private")
        if closeWindow { session.stop() }
        await system.release()
        await second.value
        let paths = await system.paths()
        if closeWindow {
            // Nothing is left of what was locked, whatever run published it.
            #expect(!paths.contains("Secret.md") && !paths.contains("Private/One.md"))
        } else {
            // The window is open: its next sync (the lock changes the index) takes the rest out.
            #expect(
                await eventuallyQuery {
                    await sync.sync(session); return await !system.paths().contains("Secret.md")
                })
        }
    }

    @Test func aWindowThatClosesWhileNothingRunsStillLeavesNoLockedNote() async throws {
        let folder = try vault()
        let session = try await makeIndexedSession(folder)
        let system = ScriptedSpotlight(holdsIndex: false)
        let sync = SpotlightSynchronizer(indexer: system, settings: { SpotlightSettings() })
        await sync.sync(session)
        #expect(await system.paths().contains("Secret.md"))
        try move(folder, "Secret.md", "Secret.md." + LockedFile.pathExtension)
        session.stop()
        // No sync is asked for the stopped session: the host settles the closed vaults.
        await sync.settleClosedVaults()
        #expect(await !system.paths().contains("Secret.md"))
        #expect(await system.paths().contains("Public.md"))
    }

    @Test func theLastWindowGoingAwayChecksEveryEntryNotOnlyTheLastRun() async throws {
        let folder = try vault()
        let session = try await makeIndexedSession(folder)
        let system = ScriptedSpotlight(holdsIndex: false)
        let sync = SpotlightSynchronizer(indexer: system, settings: { SpotlightSettings() })
        await sync.sync(session)
        try FileManager.default.removeItem(at: folder.url.appendingPathComponent("Public.md"))
        try LockedFolderStorage(vaultRoot: folder.url).mark("Private")
        session.stop()
        await sync.settleClosedVaults()
        #expect(await system.paths() == ["Secret.md"])
    }
}
