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

/// A clock the test moves by hand.
final class HandClock: @unchecked Sendable {
    private let lock = NSLock()
    private var current: Date
    init(_ start: Date) { current = start }
    var now: Date { lock.withLock { current } }
    func advance(_ seconds: TimeInterval) { lock.withLock { current = current.addingTimeInterval(seconds) } }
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
        #expect(store.load(vault: session.vault.id)?.entries.count == 2)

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
        #expect(store.load(vault: session.vault.id)?.entries.count == 2)
    }

    @Test func entriesAreBuiltAgainBeforeTheSystemCanExpireThem() async throws {
        let folder = try folder()
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        let system = RecordingSpotlight()
        let store = MemorySpotlightStateStore()
        let clock = HandClock(Date(timeIntervalSince1970: 1_000_000))
        let make = {
            SpotlightSynchronizer(
                indexer: system, settings: { SpotlightSettings() }, store: store, now: { clock.now })
        }
        let first = make()
        await first.sync(session)
        #expect(store.load(vault: session.vault.id)?.built == clock.now)
        // A launch within the renewal time continues from the saved state.
        clock.advance(SpotlightPlanner.itemRenewal - 1)
        await make().sync(session)
        #expect(await system.removeAllCalls() == 1)
        // A launch after it builds the vault again, and the saved state starts over.
        clock.advance(2)
        await make().sync(session)
        #expect(await system.removeAllCalls() == 2)
        #expect(await system.paths() == ["Garden.md", "Work/Report.md"])
        #expect(store.load(vault: session.vault.id)?.built == clock.now)
    }

    @Test func aVaultThatStaysOpenIsBuiltAgainToo() async throws {
        let folder = try folder()
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        let system = RecordingSpotlight()
        let clock = HandClock(Date(timeIntervalSince1970: 1_000_000))
        let sync = SpotlightSynchronizer(
            indexer: system, settings: { SpotlightSettings() }, now: { clock.now })
        await sync.sync(session)
        try folder.write("New.md", "# New\n\nfresh\n")
        let revision = session.indexRevision
        #expect(await eventually { session.indexRevision > revision })
        clock.advance(SpotlightPlanner.itemRenewal + 1)
        await sync.sync(session)
        #expect(await system.removeAllCalls() == 2)
        #expect(await system.paths() == ["Garden.md", "New.md", "Work/Report.md"])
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
        #expect(store.load(vault: session.vault.id)?.entries == [:])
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
        let saved = SpotlightSavedState(
            entries: ["a:b.md": "x", "a:c.md": "y"], built: Date(timeIntervalSince1970: 1000))
        store.save(saved, vault: vault)
        #expect(store.load(vault: vault) == saved)
        #expect(store.load(vault: UUID()) == nil)
        store.discard(vault: vault)
        #expect(store.load(vault: vault) == nil)
    }

    @Test func aDamagedFileOrAnotherVersionIsNoState() throws {
        let (store, directory) = try store()
        defer { try? FileManager.default.removeItem(at: directory) }
        let vault = UUID()
        store.save(SpotlightSavedState(entries: ["k": "v"], built: Date(timeIntervalSince1970: 0)), vault: vault)
        let file = store.directory.appendingPathComponent(vault.uuidString + ".json")
        try Data("{".utf8).write(to: file)
        #expect(store.load(vault: vault) == nil)
        try Data(#"{"version":999,"state":{"entries":{"k":"v"},"built":0}}"#.utf8).write(to: file)
        #expect(store.load(vault: vault) == nil)
    }
}
