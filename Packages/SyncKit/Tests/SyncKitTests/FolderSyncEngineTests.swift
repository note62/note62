import Foundation
import Testing

@testable import SyncKit

/// The engine synchronizes folders (#982): the decisions, content winning over a deletion, renames, the excluded
/// folders, the upgrade of an older state and the mass-deletion safeguard.
@Suite struct FolderSyncEngineTests {
    let server = InMemoryRemoteServer()
    let clock = TestClock()

    private func device(_ name: String, options: ((inout SyncOptions) -> Void)? = nil) -> TestDevice {
        TestDevice(
            name, server: server, clock: clock, capabilities: SyncCapabilities.full.union(.folders), options: options)
    }

    @Test func foldersAreCreatedAndDeletedOnBothSides() async throws {
        let mac = device("Mac")
        let phone = device("Phone")
        await mac.local.makeFolder("Projects/Empty")
        await server.makeFolder("Areas")

        let first = try await mac.sync()
        #expect(first.foldersCreatedRemote == ["Projects/Empty"])
        #expect(first.foldersCreatedLocal == ["Areas"])
        try await phone.sync()
        #expect(await phone.local.folders == ["Areas", "Projects", "Projects/Empty"])

        await phone.local.removeFolder("Projects")
        let deleted = try await phone.sync()
        #expect(deleted.foldersDeletedRemote == ["Projects/Empty", "Projects"])
        try await mac.sync()
        #expect(await mac.local.folders == ["Areas"])
        #expect(await server.folderPaths() == ["Areas"])
    }

    @Test func contentAddedMeanwhileWinsOverTheDeletionOfItsFolder() async throws {
        let mac = device("Mac")
        let phone = device("Phone")
        await mac.local.makeFolder("Inbox")
        await mac.local.makeFolder("Archive")
        try await mac.sync()
        try await phone.sync()

        // Inbox: the deletion reaches the server first. Archive: the new content does.
        await mac.local.removeFolder("Inbox")
        await phone.edit("Inbox/new.md", "typed on the phone\n")
        await phone.local.removeFolder("Archive")
        await mac.local.makeFolder("Archive/2026")
        try await mac.sync()
        try await phone.sync()
        try await mac.sync()
        try await phone.sync()

        for device in [mac, phone] {
            #expect(await device.local.text("Inbox/new.md") == "typed on the phone\n")
            #expect(await device.local.folders == ["Archive", "Archive/2026", "Inbox"])
        }
        #expect(await server.folderPaths() == ["Archive", "Archive/2026", "Inbox"])
    }

    @Test func aFileThatArrivesRightBeforeTheDeletionKeepsItsFolder() async throws {
        let mac = device("Mac")
        await mac.local.makeFolder("Inbox")
        try await mac.sync()
        await mac.local.removeFolder("Inbox")
        let server = self.server
        mac.hooks.setInterleave { operation, path in
            if operation == "deleteFolder" && path == "Inbox" { await server.put("Inbox/late.md", "from the phone\n") }
        }

        let report = try await mac.sync()
        mac.hooks.setInterleave(nil)
        try await mac.sync()

        #expect(report.foldersDeletedRemote.isEmpty && report.foldersCreatedLocal == ["Inbox"])
        #expect(await server.text("Inbox/late.md") == "from the phone\n")
        #expect(await mac.local.text("Inbox/late.md") == "from the phone\n")
    }

    @Test func aRenamedFolderTravelsAsADeletionAndACreation() async throws {
        let mac = device("Mac")
        let phone = device("Phone")
        await mac.local.makeFolder("Old/Empty")
        await mac.edit("Old/note.md", "text\n")
        try await mac.sync()
        try await phone.sync()

        await mac.local.removeFolder("Old")
        await mac.local.makeFolder("New/Empty")
        await mac.local.put("New/note.md", "text\n")
        try await mac.sync()
        try await phone.sync()

        #expect(await phone.local.folders == ["New", "New/Empty"])
        #expect(await phone.local.text("New/note.md") == "text\n")
        #expect(await server.folderPaths() == ["New", "New/Empty"])
    }

    @Test func aFolderStaysWhenItsLastFileIsDeleted() async throws {
        let mac = device("Mac")
        let phone = device("Phone")
        await mac.edit("Notes/only.md", "x\n")
        await mac.edit("stays.md", "stays\n")
        try await mac.sync()
        try await phone.sync()

        await mac.local.remove("Notes/only.md")
        try await mac.sync()
        try await phone.sync()

        #expect(await phone.local.paths() == ["stays.md"])
        #expect(await phone.local.folders == ["Notes"])
        #expect(await server.folderPaths() == ["Notes"])
    }

    @Test func excludedFoldersAreNotSynchronized() async throws {
        let mac = device("Mac") { $0.filter = SyncFilter(extraPatterns: ["build/"]) }
        let phone = device("Phone") { $0.filter = SyncFilter(extraPatterns: ["build/"]) }
        for folder in [".trash/old", ".git/objects", ".note62/lock-journal", "build/out", "Notes/build"] {
            await mac.local.makeFolder(folder)
        }
        for folder in [".trash/x", ".git/y", ".note62/z", "Areas/build"] { await server.makeFolder(folder) }
        try await mac.sync()
        try await phone.sync()

        #expect(await server.folderPaths().filter { !$0.hasPrefix(".") } == ["Areas", "Areas/build", "Notes"])
        #expect(await phone.local.folders == ["Areas", "Notes"])
    }

    @Test func aStateFromBeforeFoldersListsEverythingAndDeletesNoFolder() async throws {
        let mac = TestDevice(
            "Mac", server: server, clock: clock, capabilities: SyncCapabilities.full.union([.folders, .changeToken]))
        await mac.edit("Notes/a.md", "a\n")
        try await mac.sync()
        await server.makeFolder("Empty")
        await mac.local.makeFolder("Local")
        try await mac.sync()
        var old = try #require(await mac.storage.loadState())
        #expect(old.folders == ["Empty", "Local", "Notes"])
        // As the version before folders wrote it: no `folders`, and a cursor taken after a folder appeared on the
        // server, so an incremental listing would hide that folder.
        await server.makeFolder("Later")
        old.remoteToken = try await InMemorySyncAdapter(server: server, capabilities: .changeToken).list(since: nil)
            .token
        old.folders = nil
        await mac.storage.saveState(old)
        await mac.local.removeFolder("Local")

        let report = try await mac.sync()

        #expect(report.foldersDeletedRemote.isEmpty && report.foldersDeletedLocal.isEmpty)
        #expect(await mac.local.folders == ["Empty", "Later", "Local", "Notes"])
        #expect(await server.folderPaths() == ["Empty", "Later", "Local", "Notes"])
    }

    @Test func manyFoldersGoneFromTheServerTripTheSafeguard() async throws {
        let mac = device("Mac")
        for index in 0..<12 { await mac.local.makeFolder("F\(index)") }
        await mac.edit("keep/a.md", "a\n")
        try await mac.sync()
        for index in 0..<12 { await server.removeFolder("F\(index)") }

        await #expect(throws: SyncError.suspiciousRemoteDeletion(missing: 12, known: 13)) { try await mac.sync() }
        #expect(await mac.local.folders.count == 13)
    }

    @Test func manyFoldersGoneHereTripTheSafeguardButARenameDoesNot() async throws {
        let mac = device("Mac")
        for index in 0..<12 { await mac.local.makeFolder("P/F\(index)") }
        try await mac.sync()
        await mac.local.removeFolder("P")
        for index in 0..<12 { await mac.local.makeFolder("Q/F\(index)") }
        try await mac.sync()
        #expect(await server.folderPaths().allSatisfy { $0.hasPrefix("Q") })

        await mac.local.removeFolder("Q")
        await #expect(throws: SyncError.suspiciousLocalDeletion(missing: 13, known: 13)) { try await mac.sync() }
        #expect(await server.folderPaths().count == 13)
    }

    @Test func folderRecordsDoNotTripTheFileSafeguard() async throws {
        let mac = device("Mac")
        let phone = device("Phone")
        // Nine of eighteen files and one of two folders: neither limit is reached, and they are not added up.
        for index in 0..<9 { await mac.edit("Old/n\(index).md", "\(index)\n") }
        for index in 0..<9 { await mac.edit("Other/n\(index).md", "\(index)\n") }
        try await mac.sync()
        try await phone.sync()

        await mac.local.removeFolder("Old")
        try await mac.sync()
        try await phone.sync()

        #expect(await phone.local.paths().count == 9)
        #expect(await phone.local.folders == ["Other"])
    }

    @Test func stateWithoutFoldersDecodesAndFoldersRoundTrip() throws {
        let old = Data(#"{"formatVersion":1,"entries":{},"conflicts":[]}"#.utf8)
        #expect(try JSONDecoder().decode(SyncState.self, from: old).folders == nil)
        var state = SyncState()
        state.folders = ["A", "A/B"]
        let decoded = try JSONDecoder().decode(SyncState.self, from: try JSONEncoder().encode(state))
        #expect(decoded.folders == ["A", "A/B"])
        #expect(decoded.formatVersion == 1)
    }

    @Test func withoutTheCapabilityNoFolderIsTouched() async throws {
        let mac = TestDevice("Mac", server: server, clock: clock)
        await mac.local.makeFolder("Empty")
        await server.makeFolder("Remote")
        let report = try await mac.sync()
        #expect(report.madeNoChanges)
        #expect(await server.folderPaths() == ["Remote"])
        #expect(await mac.local.folders == ["Empty"])
        #expect(try #require(await mac.storage.loadState()).folders == nil)
    }

    /// A folder the vault ignores is left out like an ignored file: the change cursor does not pass it by, so it
    /// arrives once the rule is gone.
    @Test func anIgnoredFolderArrivesAfterTheRuleIsRemoved() async throws {
        let capabilities = SyncCapabilities.full.union([.folders, .changeToken])
        let storage = InMemoryStateStorage()
        func engine(_ local: InMemoryLocalStore) -> SyncEngine {
            SyncEngine(
                local: local, adapter: InMemorySyncAdapter(server: server, capabilities: capabilities),
                storage: storage, options: SyncOptions(deviceName: "Mac"), clock: { [clock] in clock.now })
        }
        await server.makeFolder("build")
        let ignoring = InMemoryLocalStore(clock: clock, ignoring: ["build"])
        try await engine(ignoring).sync()
        #expect(await ignoring.folders.isEmpty)

        let plain = InMemoryLocalStore(clock: clock)
        let report = try await engine(plain).sync()
        #expect(report.foldersCreatedLocal == ["build"])
        #expect(await plain.folders == ["build"])
    }

    /// The same for a deletion on the server of a folder the vault ignores: it reaches the vault once the rule goes.
    @Test func theDeletionOfAnIgnoredFolderArrivesAfterTheRuleIsRemoved() async throws {
        let capabilities = SyncCapabilities.full.union([.folders, .changeToken])
        let storage = InMemoryStateStorage()
        func engine(_ local: InMemoryLocalStore) -> SyncEngine {
            SyncEngine(
                local: local, adapter: InMemorySyncAdapter(server: server, capabilities: capabilities),
                storage: storage, options: SyncOptions(deviceName: "Mac"), clock: { [clock] in clock.now })
        }
        await server.makeFolder("build")
        let before = InMemoryLocalStore(clock: clock)
        try await engine(before).sync()
        #expect(await before.folders == ["build"])

        await server.removeFolder("build")
        let ignoring = InMemoryLocalStore(clock: clock, ignoring: ["build"])
        await ignoring.makeFolder("build")
        try await engine(ignoring).sync()
        #expect(await ignoring.folders == ["build"])

        let after = InMemoryLocalStore(clock: clock)
        await after.makeFolder("build")
        let report = try await engine(after).sync()
        #expect(report.foldersDeletedLocal == ["build"])
        #expect(await after.folders.isEmpty)
    }

    /// An ignored folder whose deletion the listing shows only through a folder above it (`note62d` records the
    /// deleted top alone, then lists the recreated top in full) keeps the change token as well.
    @Test func anIgnoredFolderGoneWithItsParentIsDeletedAfterTheRuleIsRemoved() async throws {
        let capabilities = SyncCapabilities.full.union([.folders, .changeToken])
        let storage = InMemoryStateStorage()
        func engine(_ local: InMemoryLocalStore) -> SyncEngine {
            SyncEngine(
                local: local, adapter: InMemorySyncAdapter(server: server, capabilities: capabilities),
                storage: storage, options: SyncOptions(deviceName: "Mac"), clock: { [clock] in clock.now })
        }
        await server.setWalksChangedFolders(true)
        await server.makeFolder("P/build")
        try await engine(InMemoryLocalStore(clock: clock)).sync()

        await server.removeFolder("P", loggingOnlyItself: true)
        let ignoring = InMemoryLocalStore(clock: clock, ignoring: ["P/build"])
        await ignoring.makeFolder("P/build")
        try await engine(ignoring).sync()  // `P` holds the ignored folder here, so it comes back on the server
        try await engine(ignoring).sync()
        #expect(await server.folderPaths() == ["P"])

        let after = InMemoryLocalStore(clock: clock)
        await after.makeFolder("P/build")
        let report = try await engine(after).sync()
        #expect(report.foldersDeletedLocal == ["P/build"])
        #expect(await after.folders == ["P"])
    }
}
