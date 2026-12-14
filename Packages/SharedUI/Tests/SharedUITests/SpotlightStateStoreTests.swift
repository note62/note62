import Foundation
import Testing
import VaultKit

@testable import SharedUI

/// A system index that remembers what was sent to it, and can be made to refuse the writes.
actor RecordingSpotlight: SpotlightIndexing {
    private let inner = MemorySpotlight()
    private(set) var indexedPaths: [String] = []
    private(set) var removedIDs: [String] = []
    private(set) var refusesIndex = false

    func refuseIndex() { refusesIndex = true }

    func index(_ items: [SpotlightItem]) async throws {
        if refusesIndex { throw CocoaError(.fileWriteUnknown) }
        indexedPaths += items.map(\.path)
        try await inner.index(items)
    }
    func remove(ids: [String]) async throws {
        removedIDs += ids
        try await inner.remove(ids: ids)
    }
    func removeAll(vault: UUID) async throws { try await inner.removeAll(vault: vault) }
    func removeAllCalls() async -> Int { await inner.removeAllCalls }
    func paths() async -> [String] { await inner.paths() }
}

@MainActor
@Suite struct SpotlightSavedStateTests {
    private func folder() throws -> TempFolder {
        let folder = try TempFolder()
        try folder.write("Garden.md", "---\ntitle: Garden plan\ntags: [home]\n---\n\nPlant #herbs in spring.\n")
        try folder.write("Work/Report.md", "# Report\n\nQuarterly numbers.\n")
        return folder
    }

    @Test func aLaunchWithASavedStateSendsOnlyTheDifference() async throws {
        let folder = try folder()
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        let system = RecordingSpotlight()
        let store = MemorySpotlightStateStore()
        let first = SpotlightSynchronizer(indexer: system, settings: { SpotlightSettings() }, store: store)
        await first.sync(session)
        #expect(store.load(vault: session.vault.id)?.count == 2)

        // The next launch: a new synchronizer, the same system index and the same saved state.
        try folder.write("New.md", "# New\n\nfresh\n")
        try FileManager.default.removeItem(at: folder.url.appendingPathComponent("Work/Report.md"))
        let revision = session.indexRevision
        #expect(await eventually { session.indexRevision > revision })
        let second = SpotlightSynchronizer(indexer: system, settings: { SpotlightSettings() }, store: store)
        await second.sync(session)

        #expect(await system.paths() == ["Garden.md", "New.md"])
        #expect(await system.removeAllCalls() == 1)
        #expect(await system.indexedPaths == ["Garden.md", "Work/Report.md", "New.md"])
        #expect(await system.removedIDs == [SpotlightIdentifier.make(vault: session.vault.id, path: "Work/Report.md")])
        #expect(store.load(vault: session.vault.id)?.count == 2)
    }

    @Test func withoutASavedStateALaunchStartsFromScratch() async throws {
        let folder = try folder()
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        let system = RecordingSpotlight()
        let sync = SpotlightSynchronizer(indexer: system, settings: { SpotlightSettings() })
        await sync.sync(session)
        let second = SpotlightSynchronizer(indexer: system, settings: { SpotlightSettings() })
        await second.sync(session)
        #expect(await system.removeAllCalls() == 2)
        #expect(await system.paths() == ["Garden.md", "Work/Report.md"])
    }

    @Test func aRunThatFailsLeavesNoStateBehind() async throws {
        let folder = try folder()
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        let system = RecordingSpotlight()
        let store = MemorySpotlightStateStore()
        let sync = SpotlightSynchronizer(indexer: system, settings: { SpotlightSettings() }, store: store)
        await system.refuseIndex()
        await sync.sync(session)
        #expect(store.load(vault: session.vault.id) == nil)
    }

    @Test func removingAVaultForgetsItsSavedState() async throws {
        let folder = try folder()
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        let store = MemorySpotlightStateStore()
        let sync = SpotlightSynchronizer(indexer: MemorySpotlight(), settings: { SpotlightSettings() }, store: store)
        await sync.sync(session)
        #expect(store.load(vault: session.vault.id) != nil)
        await sync.removeVault(session.vault.id)
        #expect(store.load(vault: session.vault.id) == nil)
    }

    @Test func switchingOffAtRunTimeEmptiesTheSavedStateToo() async throws {
        let folder = try folder()
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        var settings = SpotlightSettings()
        let store = MemorySpotlightStateStore()
        let system = RecordingSpotlight()
        let sync = SpotlightSynchronizer(indexer: system, settings: { settings }, store: store)
        await sync.sync(session)
        settings.isEnabled = false
        await sync.settingsDidChange()
        #expect(await system.paths().isEmpty)
        #expect(store.load(vault: session.vault.id) == [:])
    }
}

@Suite struct FileSpotlightStateStoreTests {
    private func store() throws -> (FileSpotlightStateStore, URL) {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        return (FileSpotlightStateStore(directory: directory.appendingPathComponent("Spotlight")), directory)
    }

    @Test func aStateSurvivesTheRoundTripAndIsDiscarded() throws {
        let (store, directory) = try store()
        defer { try? FileManager.default.removeItem(at: directory) }
        let vault = UUID()
        #expect(store.load(vault: vault) == nil)
        store.save(["a:b.md": "x", "a:c.md": "y"], vault: vault)
        #expect(store.load(vault: vault) == ["a:b.md": "x", "a:c.md": "y"])
        #expect(store.load(vault: UUID()) == nil)
        store.discard(vault: vault)
        #expect(store.load(vault: vault) == nil)
    }

    @Test func aDamagedFileOrAnotherVersionIsNoState() throws {
        let (store, directory) = try store()
        defer { try? FileManager.default.removeItem(at: directory) }
        let vault = UUID()
        store.save(["k": "v"], vault: vault)
        let file = store.directory.appendingPathComponent(vault.uuidString + ".json")
        try Data("{".utf8).write(to: file)
        #expect(store.load(vault: vault) == nil)
        try Data(#"{"version":999,"entries":{"k":"v"}}"#.utf8).write(to: file)
        #expect(store.load(vault: vault) == nil)
    }
}
