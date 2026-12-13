import Foundation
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
