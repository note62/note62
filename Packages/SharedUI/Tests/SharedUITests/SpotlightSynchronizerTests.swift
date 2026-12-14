import Foundation
import LockKit
import Testing
import VaultKit

@testable import SharedUI

/// A system index that is a dictionary.
actor MemorySpotlight: SpotlightIndexing {
    private(set) var items: [String: SpotlightItem] = [:]
    private(set) var removeAllCalls = 0

    func index(_ items: [SpotlightItem]) async throws { for item in items { self.items[item.id] = item } }
    func remove(ids: [String]) async throws { for id in ids { items[id] = nil } }
    func removeAll(vault: UUID) async throws {
        removeAllCalls += 1
        items = items.filter { $0.value.vaultID != vault }
    }
    func paths() -> [String] { items.values.map(\.path).sorted() }
}

@MainActor
@Suite struct SpotlightSynchronizerTests {
    private func folder() throws -> TempFolder {
        let folder = try TempFolder()
        try folder.write("Garden.md", "---\ntitle: Garden plan\ntags: [home]\n---\n\nPlant #herbs in spring.\n")
        try folder.write("Work/Report.md", "# Report\n\nQuarterly numbers.\n")
        return folder
    }

    @Test func aFirstSyncIndexesTheNotesWithTitleExcerptAndTags() async throws {
        let folder = try folder()
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        let system = MemorySpotlight()
        let sync = SpotlightSynchronizer(indexer: system, settings: { SpotlightSettings() })
        await sync.sync(session)
        #expect(await system.paths() == ["Garden.md", "Work/Report.md"])
        let id = SpotlightIdentifier.make(vault: session.vault.id, path: "Garden.md")
        let item = try #require(await system.items[id])
        #expect(item.title == "Garden plan")
        #expect(item.excerpt == "Plant #herbs in spring.")
        #expect(item.tags.contains("herbs") || item.tags.contains("home"))
        #expect(await system.removeAllCalls == 1)
    }

    @Test func aChangeOfTheVaultReachesTheSystemIndexAndOnlyThat() async throws {
        let folder = try folder()
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        let system = MemorySpotlight()
        let sync = SpotlightSynchronizer(indexer: system, settings: { SpotlightSettings() })
        await sync.sync(session)
        try folder.write("New.md", "# New\n\nfresh\n")
        try FileManager.default.removeItem(at: folder.url.appendingPathComponent("Work/Report.md"))
        let revision = session.indexRevision
        #expect(await eventually { session.indexRevision > revision })
        #expect(
            await eventuallyQuery {
                await sync.sync(session); return await system.paths() == ["Garden.md", "New.md"]
            })
        // Later syncs do not start from scratch.
        #expect(await system.removeAllCalls == 1)
    }

    @Test func excludedFoldersAndSwitchedOffIndexingKeepNotesOut() async throws {
        let folder = try folder()
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        let system = MemorySpotlight()
        var settings = SpotlightSettings(excludedFolders: ["Work"])
        let sync = SpotlightSynchronizer(indexer: system, settings: { settings })
        await sync.sync(session)
        #expect(await system.paths() == ["Garden.md"])
        settings.isEnabled = false
        await sync.sync(session)
        #expect(await system.paths().isEmpty)
        settings = SpotlightSettings()
        await sync.sync(session)
        #expect(await system.paths() == ["Garden.md", "Work/Report.md"])
    }

    @Test func aLaunchRemovesWhatTheEarlierOneLeft() async throws {
        let folder = try folder()
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        let system = MemorySpotlight()
        let stale = SpotlightItem(
            id: SpotlightIdentifier.make(vault: session.vault.id, path: "Gone.md"), vaultID: session.vault.id,
            path: "Gone.md", title: "Gone", excerpt: "", tags: [], fingerprint: "x")
        try await system.index([stale])
        let sync = SpotlightSynchronizer(indexer: system, settings: { SpotlightSettings() })
        await sync.sync(session)
        #expect(await system.paths() == ["Garden.md", "Work/Report.md"])
    }

    @Test func lockingANoteRemovesItFromTheSystemIndex() async throws {
        let folder = try lockNotesFolder()
        let session = try await makeLockSession(folder, services: lockServices(), indexed: true)
        defer { session.stop() }
        _ = try await session.locks.setUp(password: "pw", withRecovery: false)
        let system = MemorySpotlight()
        let sync = SpotlightSynchronizer(indexer: system, settings: { SpotlightSettings() })
        await sync.sync(session)
        #expect(await system.paths().contains("Secret.md"))
        try await session.lockNote("Secret.md")
        #expect(
            await eventuallyQuery {
                await sync.sync(session); return await !system.paths().contains("Secret.md")
            })
        #expect(await system.paths().contains("Public.md"))
        // A locked folder takes its notes out too.
        _ = try await session.lockFolder("Private")
        #expect(
            await eventuallyQuery {
                await sync.sync(session); return await !system.paths().contains { $0.hasPrefix("Private/") }
            })
        #expect(await system.paths().allSatisfy { !$0.hasSuffix(".n62lock") })
    }
}

/// A system index whose first `index` call waits until the test lets it go, so a second request can arrive meanwhile.
actor GatedSpotlight: SpotlightIndexing {
    private let inner = MemorySpotlight()
    private var gate: CheckedContinuation<Void, Never>?
    private var held = true
    private(set) var isWaiting = false

    func index(_ items: [SpotlightItem]) async throws {
        if held {
            isWaiting = true
            await withCheckedContinuation { gate = $0 }
            isWaiting = false
            held = false
        }
        try await inner.index(items)
    }
    func remove(ids: [String]) async throws { try await inner.remove(ids: ids) }
    func removeAll(vault: UUID) async throws { try await inner.removeAll(vault: vault) }
    func release() {
        gate?.resume()
        gate = nil
    }
    func paths() async -> [String] { await inner.paths() }
}

/// A system index whose first `index` call and first `remove` call each wait until the test lets them go.
actor TwoGateSpotlight: SpotlightIndexing {
    private let inner = MemorySpotlight()
    private var indexGate: CheckedContinuation<Void, Never>?
    private var removeGate: CheckedContinuation<Void, Never>?
    private var indexHeld = true
    private var removeHeld = true
    private(set) var isIndexWaiting = false
    private(set) var isRemoveWaiting = false

    func index(_ items: [SpotlightItem]) async throws {
        if indexHeld {
            indexHeld = false
            isIndexWaiting = true
            await withCheckedContinuation { indexGate = $0 }
            isIndexWaiting = false
        }
        try await inner.index(items)
    }
    func remove(ids: [String]) async throws {
        if removeHeld {
            removeHeld = false
            isRemoveWaiting = true
            await withCheckedContinuation { removeGate = $0 }
            isRemoveWaiting = false
        }
        try await inner.remove(ids: ids)
    }
    func removeAll(vault: UUID) async throws { try await inner.removeAll(vault: vault) }
    func releaseIndex() {
        indexGate?.resume()
        indexGate = nil
    }
    func releaseRemove() {
        removeGate?.resume()
        removeGate = nil
    }
    func paths() async -> [String] { await inner.paths() }
}

/// A system index whose first `removeAll` call waits until the test lets it go.
actor GatedRemoveAllSpotlight: SpotlightIndexing {
    private let inner = MemorySpotlight()
    private var gate: CheckedContinuation<Void, Never>?
    private var held = true
    private(set) var isWaiting = false

    func index(_ items: [SpotlightItem]) async throws { try await inner.index(items) }
    func remove(ids: [String]) async throws { try await inner.remove(ids: ids) }
    func removeAll(vault: UUID) async throws {
        if held {
            held = false
            isWaiting = true
            await withCheckedContinuation { gate = $0 }
            isWaiting = false
        }
        try await inner.removeAll(vault: vault)
    }
    func release() {
        gate?.resume()
        gate = nil
    }
    func paths() async -> [String] { await inner.paths() }
}

@MainActor
@Suite struct SpotlightSettingsAcrossVaultsTests {
    private func vaultFolder(_ name: String) throws -> TempFolder {
        let folder = try TempFolder()
        try folder.write("\(name).md", "# \(name)\n")
        try folder.write("Work/\(name) report.md", "# \(name) report\n")
        return folder
    }

    @Test func switchingOffRemovesTheEntriesOfAVaultThatIsNotOpenAnymore() async throws {
        let aFolder = try vaultFolder("Alpha")
        let a = try await makeIndexedSession(aFolder)
        defer { withExtendedLifetime(aFolder) {} }
        let bFolder = try vaultFolder("Beta")
        let b = try await makeIndexedSession(bFolder)
        defer { withExtendedLifetime(bFolder) {} }
        defer { b.stop() }
        let system = MemorySpotlight()
        var settings = SpotlightSettings()
        let sync = SpotlightSynchronizer(indexer: system, settings: { settings })
        await sync.sync(a)
        await sync.sync(b)
        #expect(await system.paths().count == 4)
        a.stop()
        settings.isEnabled = false
        await sync.settingsDidChange()
        #expect(await system.paths().isEmpty)
        // Both come back when indexing is on again and the vaults are synced.
        settings.isEnabled = true
        await sync.settingsDidChange()
        #expect(await system.paths().count == 2)
    }

    @Test func anExcludedFolderTakesOnlyItsEntriesOutOfAClosedVault() async throws {
        let aFolder = try vaultFolder("Alpha")
        let a = try await makeIndexedSession(aFolder)
        defer { withExtendedLifetime(aFolder) {} }
        let bFolder = try vaultFolder("Beta")
        let b = try await makeIndexedSession(bFolder)
        defer { withExtendedLifetime(bFolder) {} }
        defer { b.stop() }
        let system = MemorySpotlight()
        var settings = SpotlightSettings()
        let sync = SpotlightSynchronizer(indexer: system, settings: { settings })
        await sync.sync(a)
        await sync.sync(b)
        a.stop()
        settings.excludedFolders = ["Work"]
        await sync.settingsDidChange()
        #expect(await system.paths() == ["Alpha.md", "Beta.md"])
    }

    @Test func theChangeIsHandledOnceForEveryWindowNotUsedUpByTheFirst() async throws {
        let oneFolder = try vaultFolder("Alpha")
        let one = try await makeIndexedSession(oneFolder)
        defer { withExtendedLifetime(oneFolder) {} }
        let twoFolder = try vaultFolder("Beta")
        let two = try await makeIndexedSession(twoFolder)
        defer { withExtendedLifetime(twoFolder) {} }
        defer {
            one.stop()
            two.stop()
        }
        let system = MemorySpotlight()
        var settings = SpotlightSettings()
        let sync = SpotlightSynchronizer(indexer: system, settings: { settings })
        await sync.sync(one)
        await sync.sync(two)
        settings.excludedFolders = ["Work"]
        // Two windows hear about the same change; both vaults are brought up to date by the first call.
        await sync.settingsDidChange()
        await sync.settingsDidChange()
        #expect(await system.paths() == ["Alpha.md", "Beta.md"])
    }

    @Test func aVaultOnlyTheRegistryKnowsLosesItsEntriesWhenIndexingIsSwitchedOff() async throws {
        let system = MemorySpotlight()
        let vault = UUID()
        try await system.index([
            SpotlightItem(
                id: SpotlightIdentifier.make(vault: vault, path: "Old.md"), vaultID: vault, path: "Old.md",
                title: "Old", excerpt: "", tags: [], fingerprint: "x")
        ])
        var settings = SpotlightSettings()
        let registry = MemorySpotlightVaultRegistry([vault])
        let sync = SpotlightSynchronizer(indexer: system, settings: { settings }, registry: registry)
        settings.isEnabled = false
        await sync.settingsDidChange()
        #expect(await system.paths().isEmpty)
        #expect(registry.vaults().isEmpty)
    }

    @Test func aRequestOfASecondWindowSurvivesTheEndOfTheFirstOneMidRun() async throws {
        let folder = try vaultFolder("Alpha")
        let first = try await makeIndexedSession(folder)
        let second = try await makeIndexedSession(folder)
        defer { second.stop() }
        let system = GatedSpotlight()
        let sync = SpotlightSynchronizer(indexer: system, settings: { SpotlightSettings() })
        let run = Task { await sync.sync(first) }
        #expect(await eventuallyQuery { await system.isWaiting })
        // The second window asks while the first run waits, and the first window closes.
        await sync.sync(second)
        first.stop()
        try folder.write("Late.md", "# Late\n")
        let revision = second.indexRevision
        #expect(await eventually { second.indexRevision > revision })
        await system.release()
        await run.value
        #expect(await system.paths().contains("Late.md"))
    }

    @Test func aCleanupOfAClosedVaultWaitsForTheRunThatIsStillPublishing() async throws {
        let folder = try vaultFolder("Alpha")
        defer { withExtendedLifetime(folder) {} }
        let session = try await makeIndexedSession(folder)
        let system = GatedSpotlight()
        var settings = SpotlightSettings()
        let sync = SpotlightSynchronizer(indexer: system, settings: { settings })
        let run = Task { await sync.sync(session) }
        #expect(await eventuallyQuery { await system.isWaiting })
        // The window closes while the first entries are on their way, and the user switches indexing off.
        session.stop()
        settings.isEnabled = false
        await sync.settingsDidChange()
        await system.release()
        await run.value
        #expect(await system.paths().isEmpty)
    }

    @Test func aWindowThatReopensTheVaultDuringTheDeferredCleanupIsServed() async throws {
        let folder = try vaultFolder("Alpha")
        defer { withExtendedLifetime(folder) {} }
        let closing = try await makeIndexedSession(folder)
        try folder.write("Late.md", "# Late\n")
        let reopened = try await makeIndexedSession(folder)
        defer { reopened.stop() }
        let system = TwoGateSpotlight()
        var settings = SpotlightSettings()
        let sync = SpotlightSynchronizer(indexer: system, settings: { settings })
        let run = Task { await sync.sync(closing) }
        #expect(await eventuallyQuery { await system.isIndexWaiting })
        closing.stop()
        settings.excludedFolders = ["Work"]
        await sync.settingsDidChange()
        await system.releaseIndex()
        // The run is over; the cleanup of the closed vault is suspended in the system index.
        #expect(await eventuallyQuery { await system.isRemoveWaiting })
        await sync.sync(reopened)
        await system.releaseRemove()
        await run.value
        #expect(await system.paths() == ["Alpha.md", "Late.md"])
    }

    @Test func theImmediateCleanupOfAKnownVaultDoesNotOverlapASyncOfItsReopening() async throws {
        let folder = try vaultFolder("Alpha")
        defer { withExtendedLifetime(folder) {} }
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        let vault = session.vault.id
        let system = GatedRemoveAllSpotlight()
        // Entries from an earlier launch that only the registry knows about.
        try await system.index([
            SpotlightItem(
                id: SpotlightIdentifier.make(vault: vault, path: "Old.md"), vaultID: vault, path: "Old.md",
                title: "Old", excerpt: "", tags: [], fingerprint: "x")
        ])
        var settings = SpotlightSettings()
        let sync = SpotlightSynchronizer(
            indexer: system, settings: { settings }, registry: MemorySpotlightVaultRegistry([vault]))
        settings.excludedFolders = ["Work"]
        let change = Task { await sync.settingsDidChange() }
        #expect(await eventuallyQuery { await system.isWaiting })
        // The vault reopens while the cleanup is suspended in the system index.
        await sync.sync(session)
        await system.release()
        await change.value
        #expect(await system.paths() == ["Alpha.md"])
        // What the synchronizer remembers is what the index holds: a later sync changes nothing.
        await sync.sync(session)
        #expect(await system.paths() == ["Alpha.md"])
    }

    @Test func removingAVaultWaitsForTheRunAndTakesEverythingOut() async throws {
        let folder = try vaultFolder("Alpha")
        defer { withExtendedLifetime(folder) {} }
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        let system = TwoGateSpotlight()
        let registry = MemorySpotlightVaultRegistry()
        let sync = SpotlightSynchronizer(indexer: system, settings: { SpotlightSettings() }, registry: registry)
        let run = Task { await sync.sync(session) }
        #expect(await eventuallyQuery { await system.isIndexWaiting })
        await sync.removeVault(session.vault.id)
        await system.releaseIndex()
        await run.value
        #expect(await system.paths().isEmpty)
        #expect(registry.vaults().isEmpty)
        // The vault can come back: the next sync starts from scratch.
        await sync.sync(session)
        #expect(await system.paths() == ["Alpha.md", "Work/Alpha report.md"])
    }

    @Test func theStartRemovesVaultsTheAppDoesNotKnowAnyMoreAndKeepsTheOthers() async throws {
        let system = MemorySpotlight()
        let kept = UUID()
        let forgotten = UUID()
        let lost = UUID()
        for vault in [kept, forgotten, lost] {
            try await system.index([
                SpotlightItem(
                    id: SpotlightIdentifier.make(vault: vault, path: "A.md"), vaultID: vault, path: "A.md",
                    title: "A", excerpt: "", tags: [], fingerprint: "x")
            ])
        }
        let registry = MemorySpotlightVaultRegistry([kept, forgotten])
        let sync = SpotlightSynchronizer(indexer: system, settings: { SpotlightSettings() }, registry: registry)
        await sync.reconcile(knownVaults: [kept])
        let left = await system.items.values.map(\.vaultID)
        // `lost` was never in the registry, so the synchronizer cannot know it: only the registry is the memory.
        #expect(Set(left) == [kept, lost])
        #expect(registry.vaults() == [kept])
    }

    @Test func anOpenVaultIsNeverRemovedByTheStartReconcile() async throws {
        let folder = try vaultFolder("Alpha")
        defer { withExtendedLifetime(folder) {} }
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        let system = MemorySpotlight()
        let sync = SpotlightSynchronizer(indexer: system, settings: { SpotlightSettings() })
        await sync.sync(session)
        await sync.reconcile(knownVaults: [])
        #expect(await system.paths().count == 2)
        session.stop()
        await sync.reconcile(knownVaults: [])
        #expect(await system.paths().isEmpty)
    }

    @Test func removingAClosedVaultTakesItsEntriesOutAndLaterRunsStartFresh() async throws {
        let folder = try vaultFolder("Alpha")
        defer { withExtendedLifetime(folder) {} }
        let session = try await makeIndexedSession(folder)
        let system = MemorySpotlight()
        let registry = MemorySpotlightVaultRegistry()
        let sync = SpotlightSynchronizer(indexer: system, settings: { SpotlightSettings() }, registry: registry)
        await sync.sync(session)
        session.stop()
        await sync.removeVault(session.vault.id)
        #expect(await system.paths().isEmpty)
        #expect(registry.vaults().isEmpty)
    }
}
