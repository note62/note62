import Foundation
@_spi(Testing) import LockKit
import Testing
import VaultKit

@testable import SyncKit

// Lock journal: a transition of another device that is not finished, conflicts and failed downloads.
extension LockJournalSyncTests {
    @Test func theChangeTokenStaysWhereItIsWhenARecordCannotBeDownloaded() async throws {
        let hooks = AdapterHooks()
        let refusing = JournalReadRefusingAdapter(
            base: InMemorySyncAdapter(server: server, capabilities: [.conditionalWrite, .changeToken], hooks: hooks))
        let mac = TestDevice("Mac", clock: clock, adapter: refusing, hooks: hooks, lock: support("mac"))
        await mac.local.put("a.md", "one\n")
        try await mac.sync()
        try await mac.sync()
        let before = await mac.storage.state?.remoteToken
        #expect(before != nil)
        // A record of another device appears; it cannot be downloaded.
        let entry = try record("a.md", "a.md.n62lock", by: "phone")
        await server.put(entry.path, entry.data)
        await server.put("b.md", "other\n")

        let report = try await mac.sync()
        #expect(report.failed.isEmpty && !report.lockJournalFailures.isEmpty)
        let after = await mac.storage.state?.remoteToken
        #expect(after == before, "the record would not be listed again")
    }

    @Test func anEditMadeWhileTheOtherDeviceIsStillLockingIsNeverUploadedReadable() async throws {
        let mac = device("Mac")
        await mac.local.put("Secret.md", "one\n")
        try await mac.sync()
        // The record and the encrypted file are on the server, the readable file is too: the other device stopped
        // in the middle of the transition.
        let entry = try record("Secret.md", "Secret.md.n62lock", by: "phone")
        await server.put(entry.path, entry.data)
        await server.put("Secret.md.n62lock", cipher)
        await mac.edit("Secret.md", "edited on the Mac\n")

        for _ in 0..<2 {
            let report = try await mac.sync()
            #expect(report.lockDeferred == ["Secret.md"] && report.uploaded.isEmpty)
            #expect(await mac.local.text("Secret.md") == "edited on the Mac\n")
            #expect(await server.text("Secret.md") == "one\n")
        }
        // The other device finishes: the edit becomes an encrypted conflict copy, it is not lost.
        await server.remove("Secret.md")
        let done = try await mac.sync()
        #expect(await mac.local.text("Secret.md") == nil)
        let copy = try #require(done.conflicts.first?.copyPath)
        #expect(await mac.local.text(copy) == "ENC:" + String("edited on the Mac\n".reversed()))
        for path in await server.paths() { #expect(await server.text(path)?.contains("edited on the Mac") != true) }
    }

    @Test func aReadableFileWaitsWhenItsEncryptedTwinCannotBeDownloaded() async throws {
        let hooks = AdapterHooks()
        let mac = TestDevice(
            "Mac", clock: clock,
            adapter: TwinRefusingAdapter(base: InMemorySyncAdapter(server: server, hooks: hooks)), hooks: hooks,
            lock: support("mac"))
        await mac.local.put("Secret.md", "one\n")
        try await mac.sync()
        let entry = try record("Secret.md", "Secret.md.n62lock", by: "phone")
        await server.put(entry.path, entry.data)
        await server.put("Secret.md.n62lock", cipher)
        await server.remove("Secret.md")

        let report = try await mac.sync()
        #expect(report.lockDeferred == ["Secret.md"] && report.lockErased.isEmpty)
        #expect(await mac.local.text("Secret.md") == "one\n")
        let trashed = await mac.local.trashed
        let erased = await mac.local.erased
        #expect(trashed.isEmpty && erased.isEmpty)
        #expect(await mac.history.records.filter { $0.path == "Secret.md" }.allSatisfy { $0.reason == .saved })
        // An edit made meanwhile is not uploaded readable either.
        await mac.edit("Secret.md", "edited\n")
        try await mac.sync()
        #expect(await server.text("Secret.md") == nil)
    }
}

/// A server that refuses to hand out the encrypted files (a per-file error, not one of the run).
private struct TwinRefusingAdapter: SyncAdapter {
    let base: InMemorySyncAdapter
    var identifier: String { base.identifier }
    var capabilities: SyncCapabilities { base.capabilities }

    func list(since token: String?) async throws -> RemoteListing { try await base.list(since: token) }
    func stat(_ path: String) async throws -> RemoteFileInfo? { try await base.stat(path) }
    func read(_ path: String) async throws -> RemoteFile {
        if path.hasSuffix(".n62lock") { throw SyncAdapterError.rejected(path) }
        return try await base.read(path)
    }
    func write(_ path: String, data: Data, condition: WriteCondition) async throws -> RemoteFileInfo {
        try await base.write(path, data: data, condition: condition)
    }
    func move(from source: String, to destination: String) async throws -> RemoteFileInfo {
        try await base.move(from: source, to: destination)
    }
    func delete(_ path: String, ifVersion version: String?) async throws {
        try await base.delete(path, ifVersion: version)
    }
}

/// A server that refuses to hand out the journal records (a per-file error, not one of the run).
private struct JournalReadRefusingAdapter: SyncAdapter {
    let base: InMemorySyncAdapter
    var identifier: String { base.identifier }
    var capabilities: SyncCapabilities { base.capabilities }

    func list(since token: String?) async throws -> RemoteListing { try await base.list(since: token) }
    func stat(_ path: String) async throws -> RemoteFileInfo? { try await base.stat(path) }
    func read(_ path: String) async throws -> RemoteFile {
        if path.hasPrefix(".note62/lock-journal/") && !path.contains("/acks/") { throw SyncAdapterError.rejected(path) }
        return try await base.read(path)
    }
    func write(_ path: String, data: Data, condition: WriteCondition) async throws -> RemoteFileInfo {
        try await base.write(path, data: data, condition: condition)
    }
    func move(from source: String, to destination: String) async throws -> RemoteFileInfo {
        try await base.move(from: source, to: destination)
    }
    func delete(_ path: String, ifVersion version: String?) async throws {
        try await base.delete(path, ifVersion: version)
    }
}
