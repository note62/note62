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
}
