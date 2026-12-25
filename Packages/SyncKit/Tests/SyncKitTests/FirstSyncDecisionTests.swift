import Foundation
import Testing
import VaultKit

@testable import SyncKit

/// The first run of a device that joins a server which already holds notes, while the device holds notes of its own:
/// it stops and asks, then merges, takes the server's content or overwrites the server (#977).
@Suite struct FirstSyncDecisionTests {
    /// A server that reports content hashes (`note62d`): files with the same content on both sides are recognized.
    private static let withHash: SyncCapabilities = [.conditionalWrite, .serverSideMove, .contentHash]

    private struct Join {
        let first: TestDevice
        let second: TestDevice
        let server: InMemoryRemoteServer
    }

    /// The first device owns `serverFiles` on the server; the second one holds `localFiles` and asks on its first run.
    private func joiningDevice(
        server serverFiles: [String: String], local localFiles: [String: String],
        options: ((inout SyncOptions) -> Void)? = nil
    ) async throws -> Join {
        let server = InMemoryRemoteServer()
        let clock = TestClock()
        let first = TestDevice("first", server: server, clock: clock, capabilities: Self.withHash)
        for (path, text) in serverFiles { await first.local.put(path, text) }
        try await first.sync()
        let second = TestDevice(
            "second", server: server, clock: clock, capabilities: Self.withHash,
            options: { syncOptions in
                options?(&syncOptions)
                syncOptions.firstSync = .ask
            })
        for (path, text) in localFiles { await second.local.put(path, text) }
        return Join(first: first, second: second, server: server)
    }

    private func serverSnapshot(_ server: InMemoryRemoteServer) async -> [String: String] {
        var result: [String: String] = [:]
        for path in await server.paths() { result[path] = await server.text(path) }
        return result
    }

    // MARK: The pause

    @Test func theFirstRunStopsBeforeAnyTransferWhenBothSidesHoldNotes() async throws {
        let join = try await joiningDevice(
            server: ["Projects/plan.md": "# Plan\n", "Ideas.md": "# Ideas\n"], local: ["Mine.md": "# Mine\n"])
        let second = join.second
        let server = join.server
        let before = await serverSnapshot(server)

        await #expect(throws: SyncError.firstSyncNeedsDecision(localFiles: 1, remoteFiles: 2)) {
            try await second.sync()
        }

        #expect(await serverSnapshot(server) == before)
        #expect(await second.local.text("Mine.md") == "# Mine\n")
        #expect(await second.local.data("Ideas.md") == nil)
        // Nothing was recorded: the next run asks again.
        await #expect(throws: SyncError.firstSyncNeedsDecision(localFiles: 1, remoteFiles: 2)) {
            try await second.sync()
        }
    }

    @Test func nothingIsAskedWhenOneSideIsEmpty() async throws {
        let join = try await joiningDevice(server: ["Ideas.md": "# Ideas\n"], local: [:])
        let second = join.second
        let report = try await second.sync()
        #expect(report.downloaded == ["Ideas.md"])

        let server = InMemoryRemoteServer()
        let alone = TestDevice("alone", server: server, clock: TestClock(), options: { $0.firstSync = .ask })
        await alone.local.put("Mine.md", "# Mine\n")
        #expect(try await alone.sync().uploaded == ["Mine.md"])
    }

    @Test func untouchedStarterFilesAreNoNotesToAskAbout() async throws {
        let join = try await joiningDevice(server: ["Ideas.md": "# Ideas\n"], local: ["Welcome.md": "Hi\n"])
        let second = join.second
        await second.local.recordStarterFile("Welcome.md")

        let report = try await second.sync()

        #expect(report.removedStarterFiles == ["Welcome.md"])
        #expect(report.downloaded == ["Ideas.md"])
    }

    @Test func aLaterRunNeverAsks() async throws {
        let join = try await joiningDevice(server: ["Ideas.md": "# Ideas\n"], local: [:])
        let first = join.first
        let second = join.second
        try await second.sync()
        await second.edit("Mine.md", "# Mine\n")
        await first.edit("Other.md", "# Other\n")
        try await first.sync()

        let report = try await second.sync()

        #expect(report.uploaded == ["Mine.md"])
        #expect(report.downloaded == ["Other.md"])
    }

    @Test func anAccountThatSynchronizedAnEmptyVaultNeverAsks() async throws {
        let join = try await joiningDevice(server: [:], local: [:])
        let first = join.first
        let second = join.second
        try await second.sync()
        await first.edit("Ideas.md", "# Ideas\n")
        try await first.sync()
        await second.edit("Mine.md", "# Mine\n")

        let report = try await second.sync()

        #expect(report.uploaded == ["Mine.md"])
        #expect(report.downloaded == ["Ideas.md"])
    }

    @Test func anAccountWhoseFilesWereAllDeletedNeverAsks() async throws {
        let join = try await joiningDevice(server: ["Ideas.md": "# Ideas\n"], local: [:])
        let first = join.first
        let second = join.second
        try await second.sync()
        await first.local.remove("Ideas.md")
        try await first.sync()
        // The server lists no file at all, so the deletion is asked about and confirmed (#1269).
        #expect(try await second.confirmingDeletion(on: join.server).deletedLocal == ["Ideas.md"])
        await first.edit("Other.md", "# Other\n")
        try await first.sync()
        await second.edit("Mine.md", "# Mine\n")

        let report = try await second.sync()

        #expect(report.uploaded == ["Mine.md"])
        #expect(report.downloaded == ["Other.md"])
    }

    @Test func theStateRemembersTheWaitOnlyWhileItLasts() throws {
        let waiting = try JSONEncoder().encode(SyncState(awaitsFirstSync: true))
        let fresh = try JSONDecoder().decode(SyncState.self, from: waiting)
        #expect(fresh.awaitsFirstSync)

        let synchronized = SyncState()
        let data = try JSONEncoder().encode(synchronized)
        #expect(String(bytes: data, encoding: .utf8)?.contains("awaitsFirstSync") == false)
        #expect(try JSONDecoder().decode(SyncState.self, from: data) == synchronized)

        // A state written before the key existed has synchronized.
        let legacy = try JSONDecoder().decode(SyncState.self, from: Data(#"{"formatVersion":1,"entries":{}}"#.utf8))
        #expect(!legacy.awaitsFirstSync)
    }

    // MARK: Merge

    @Test func mergeKeepsTheBehaviorOfBothSides() async throws {
        let join = try await joiningDevice(
            server: ["Ideas.md": "# Ideas\n"], local: ["Mine.md": "# Mine\n"])
        let first = join.first
        let second = join.second
        await second.engine.setFirstSyncMode(.merge)

        let report = try await second.sync()

        #expect(report.uploaded == ["Mine.md"])
        #expect(report.downloaded == ["Ideas.md"])
        try await first.sync()
        #expect(await first.local.text("Mine.md") == "# Mine\n")
    }

    // MARK: Use the server

    @Test func useTheServerMovesLocalNotesToTheTrashAndDownloadsTheServer() async throws {
        let join = try await joiningDevice(
            server: ["Projects/plan.md": "# Plan\n", "Ideas.md": "# Ideas\n", "Same.md": "same\n"],
            local: ["Mine.md": "# Mine\n", "Projects/plan.md": "# My plan\n", "Same.md": "same\n"])
        let first = join.first
        let second = join.second
        let server = join.server
        let before = await serverSnapshot(server)
        await second.engine.setFirstSyncMode(.useServer)

        let report = try await second.sync()

        #expect(report.trashedForServer == ["Mine.md", "Projects/plan.md"])
        #expect(report.uploaded.isEmpty)
        #expect(Set(report.downloaded) == ["Projects/plan.md", "Ideas.md"])
        #expect(await second.local.hasTrashed("Mine.md"))
        #expect(await second.local.hasTrashed("Projects/plan.md"))
        #expect(await second.local.data("Mine.md") == nil)
        #expect(await second.local.text("Projects/plan.md") == "# Plan\n")
        #expect(await second.local.text("Same.md") == "same\n")
        #expect(await serverSnapshot(server) == before)
        #expect(try await first.sync().madeNoChanges)
        #expect(try await second.sync().madeNoChanges)
    }

    @Test func useTheServerWithoutContentHashesTrashesEveryLocalFile() async throws {
        let server = InMemoryRemoteServer()
        let clock = TestClock()
        let first = TestDevice("first", server: server, clock: clock, capabilities: .full)
        await first.local.put("Same.md", "same\n")
        try await first.sync()
        let second = TestDevice(
            "second", server: server, clock: clock, capabilities: .full, options: { $0.firstSync = .useServer })
        await second.local.put("Same.md", "same\n")

        let report = try await second.sync()

        // The local copy is in the trash, the server's is downloaded: nothing is lost either way.
        #expect(report.trashedForServer == ["Same.md"])
        #expect(await second.local.hasTrashed("Same.md"))
        #expect(await second.local.text("Same.md") == "same\n")
    }

    // MARK: Use this Mac

    @Test func useThisMacOverwritesTheServerAndDeletesWhatOnlyTheServerHolds() async throws {
        let join = try await joiningDevice(
            server: ["Projects/plan.md": "# Plan\n", "Ideas.md": "# Ideas\n"],
            local: ["Mine.md": "# Mine\n", "Projects/plan.md": "# My plan\n"])
        let first = join.first
        let second = join.second
        let server = join.server
        await second.engine.setFirstSyncMode(.useThisMac)

        let report = try await second.sync()

        #expect(Set(report.uploaded) == ["Mine.md", "Projects/plan.md"])
        #expect(report.deletedRemote == ["Ideas.md"])
        #expect(report.downloaded.isEmpty && report.conflicts.isEmpty && report.merged.isEmpty)
        #expect(await serverSnapshot(server) == ["Mine.md": "# Mine\n", "Projects/plan.md": "# My plan\n"])
        #expect(await second.local.text("Projects/plan.md") == "# My plan\n")

        // The other device follows; what it loses goes to its trash and history.
        let other = try await first.sync()
        #expect(other.deletedLocal == ["Ideas.md"])
        #expect(await first.local.hasTrashed("Ideas.md"))
        #expect(await first.local.text("Projects/plan.md") == "# My plan\n")
        #expect(try await second.sync().madeNoChanges)
    }

    @Test func useThisMacKeepsTheBaseOfFilesThatAreTheSameOnBothSides() async throws {
        let text = "one\ntwo\nthree\nfour\nfive\n"
        let join = try await joiningDevice(
            server: ["Same.md": text, "Ideas.md": "# Ideas\n"], local: ["Same.md": text, "Mine.md": "# Mine\n"])
        let first = join.first
        let second = join.second
        await second.engine.setFirstSyncMode(.useThisMac)
        let report = try await second.sync()
        #expect(!report.uploaded.contains("Same.md"))

        // Both devices change different lines of the shared file: the recorded base merges them.
        await first.edit("Same.md", "ONE\ntwo\nthree\nfour\nfive\n")
        try await first.sync()
        await second.edit("Same.md", "one\ntwo\nthree\nfour\nFIVE\n")
        let merging = try await second.sync()

        #expect(merging.merged == ["Same.md"])
        #expect(merging.conflicts.isEmpty)
        #expect(await second.local.text("Same.md") == "ONE\ntwo\nthree\nfour\nFIVE\n")
    }

    @Test func useThisMacKeepsTheBaseOfAFileItMovesOnTheServer() async throws {
        let text = "one\ntwo\nthree\nfour\nfive\n"
        let join = try await joiningDevice(server: ["Old.md": text, "Ideas.md": "# Ideas\n"], local: ["New.md": text])
        let first = join.first
        let second = join.second
        await second.engine.setFirstSyncMode(.useThisMac)
        let report = try await second.sync()
        #expect(report.moved.map(\.to) == ["New.md"])

        try await first.sync()
        await first.edit("New.md", "ONE\ntwo\nthree\nfour\nfive\n")
        try await first.sync()
        await second.edit("New.md", "one\ntwo\nthree\nfour\nFIVE\n")
        let merging = try await second.sync()

        #expect(merging.merged == ["New.md"])
        #expect(merging.conflicts.isEmpty)
    }

    @Test func useThisMacKeepsTheBaseOfAFileRenamedOnlyInCase() async throws {
        let text = "one\ntwo\nthree\nfour\nfive\n"
        let join = try await joiningDevice(server: ["Old.md": text, "Ideas.md": "# Ideas\n"], local: ["old.md": text])
        let first = join.first
        let second = join.second
        await second.engine.setFirstSyncMode(.useThisMac)
        try await second.sync()
        #expect(await serverSnapshot(join.server) == ["old.md": text])

        try await first.sync()
        await first.edit("old.md", "ONE\ntwo\nthree\nfour\nfive\n")
        try await first.sync()
        await second.edit("old.md", "one\ntwo\nthree\nfour\nFIVE\n")
        let merging = try await second.sync()

        #expect(merging.merged == ["old.md"])
        #expect(merging.conflicts.isEmpty)
    }

    @Test func useThisMacWithoutContentHashesStillWins() async throws {
        let server = InMemoryRemoteServer()
        let clock = TestClock()
        let first = TestDevice("first", server: server, clock: clock, capabilities: .full)
        await first.local.put("A.md", "server\n")
        await first.local.put("B.md", "only server\n")
        try await first.sync()
        let second = TestDevice(
            "second", server: server, clock: clock, capabilities: .full, options: { $0.firstSync = .useThisMac })
        await second.local.put("A.md", "mac\n")

        let report = try await second.sync()

        #expect(report.uploaded == ["A.md"])
        #expect(report.deletedRemote == ["B.md"])
        #expect(await serverSnapshot(server) == ["A.md": "mac\n"])
    }

    @Test func aChangeOnTheServerDuringUseThisMacWinsOverTheDeletion() async throws {
        let join = try await joiningDevice(
            server: ["Ideas.md": "# Ideas\n"], local: ["Mine.md": "# Mine\n"])
        let second = join.second
        let server = join.server
        await second.engine.setFirstSyncMode(.useThisMac)
        // Another device changes the file between the listing and the deletion.
        second.hooks.setInterleave { operation, path in
            if operation == "delete" && path == "Ideas.md" { _ = await server.put("Ideas.md", "# Ideas, edited\n") }
        }

        let report = try await second.sync()
        second.hooks.setInterleave(nil)

        #expect(report.deletedRemote.isEmpty)
        #expect(await server.text("Ideas.md") == "# Ideas, edited\n")
        #expect(await second.local.text("Ideas.md") == "# Ideas, edited\n")
    }

    // MARK: Safeguards

    @Test func useThisMacStopsAtTheMassDeletionSafeguard() async throws {
        var serverFiles: [String: String] = ["Shared.md": "server\n"]
        for number in 1...12 { serverFiles["Notes/\(number).md"] = "note \(number)\n" }
        let join = try await joiningDevice(server: serverFiles, local: ["Shared.md": "mac\n"])
        let second = join.second
        let server = join.server
        let before = await serverSnapshot(server)
        await second.engine.setFirstSyncMode(.useThisMac)

        await #expect(throws: SyncError.suspiciousLocalDeletion(missing: 12, known: 13)) {
            try await second.sync()
        }
        #expect(await serverSnapshot(server) == before)
        #expect(await second.local.text("Shared.md") == "mac\n")

        // Nothing of the choice was recorded: a run that asks still asks.
        await second.engine.setFirstSyncMode(.ask)
        await #expect(throws: SyncError.firstSyncNeedsDecision(localFiles: 1, remoteFiles: 13)) {
            try await second.sync()
        }
    }

    @Test func useThisMacPassesTheSafeguardOnlyWithTheConfirmation() async throws {
        var serverFiles: [String: String] = ["Shared.md": "server\n"]
        for number in 1...12 { serverFiles["Notes/\(number).md"] = "note \(number)\n" }
        let join = try await joiningDevice(
            server: serverFiles, local: ["Shared.md": "mac\n"], options: { $0.allowMassLocalDeletion = true })
        let second = join.second
        let server = join.server
        await second.engine.setFirstSyncMode(.useThisMac)

        let report = try await second.sync()

        #expect(report.deletedRemote.count == 12)
        #expect(await serverSnapshot(server) == ["Shared.md": "mac\n"])
    }

    // MARK: Encrypted vault

    @Test func theEncryptedVaultJoinAsksAndTakesTheChoice() async throws {
        let server = InMemoryRemoteServer()
        let clock = TestClock()
        let created = try await createVault(on: server)
        let mac = TestDevice("Mac", clock: clock, encrypted: created.adapter)
        await mac.edit("Projects/plan.md", "# Plan\n")
        try await mac.sync()
        let opened = try await openVault(on: server)
        let joining = TestDevice("Second", clock: clock, encrypted: opened.adapter)
        await joining.engine.setFirstSyncMode(.ask)
        await joining.local.put("Mine.md", "# Mine\n")

        await #expect(throws: SyncError.firstSyncNeedsDecision(localFiles: 1, remoteFiles: 1)) {
            try await joining.sync()
        }

        await joining.engine.setFirstSyncMode(.useServer)
        let report = try await joining.sync()
        #expect(report.trashedForServer == ["Mine.md"])
        #expect(report.downloaded == ["Projects/plan.md"])
        #expect(report.uploaded.isEmpty)
        #expect(try await mac.sync().madeNoChanges)
    }

    // MARK: A vault of real size

    /// Thousands of notes on both sides, some of them shared: each choice finishes well within the limit and leaves
    /// exactly the side it chose.
    @Test(arguments: [FirstSyncMode.useServer, .useThisMac])
    func aVaultOfRealSizeTakesTheChoiceInTime(_ mode: FirstSyncMode) async throws {
        let count = 2_000
        var serverFiles: [String: String] = [:]
        var localFiles: [String: String] = [:]
        let body = String(repeating: "Lorem ipsum dolor sit amet. ", count: 40)
        for number in 0..<count {
            serverFiles["Server/\(number / 100)/Note \(number).md"] = "# Server \(number)\n\(body)\n"
            localFiles["Mac/\(number / 100)/Note \(number).md"] = "# Mac \(number)\n\(body)\n"
        }
        for number in 0..<200 { serverFiles["Shared/\(number).md"] = "server \(number)\n" }
        for number in 0..<200 { localFiles["Shared/\(number).md"] = "mac \(number)\n" }
        let join = try await joiningDevice(
            server: serverFiles, local: localFiles, options: { $0.allowMassLocalDeletion = true })
        await join.second.engine.setFirstSyncMode(mode)

        let started = ContinuousClock.now
        let report = try await join.second.sync()
        let elapsed = ContinuousClock.now - started

        #expect(elapsed < .seconds(60), "took \(elapsed)")
        #expect(report.failed.isEmpty && report.deferred.isEmpty && report.conflicts.isEmpty)
        let expected = mode == .useServer ? serverFiles : localFiles
        #expect(await serverSnapshot(join.server) == expected)
        if mode == .useServer {
            #expect(report.trashedForServer.count == count + 200)
            #expect(await join.second.local.text("Shared/7.md") == "server 7\n")
        } else {
            #expect(report.deletedRemote.count == count)
            #expect(report.uploaded.count == count + 200)
        }
        print("first sync \(mode) of \(count + 200) + \(count + 200) files took \(elapsed)")
    }
}
