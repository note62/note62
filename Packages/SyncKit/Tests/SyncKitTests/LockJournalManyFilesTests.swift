import Foundation
@_spi(Testing) import LockKit
import Testing
import VaultKit

@testable import SyncKit

// Locking a note with many attachments replaces many paths at once: that is not a mass deletion.
extension LockJournalSyncTests {
    @Test func lockingANoteWithManyAttachmentsIsNotAMassDeletionOnTheOtherDevice() async throws {
        let mac = device("Mac")
        let names = ["Secret.md"] + (1...10).map { "attachments/a\($0).png" }
        for name in names { await mac.local.put(name, "plain \(name)\n") }
        try await mac.sync()
        // The other device encrypted everything in place: eleven readable paths became eleven encrypted ones.
        let items = names.map { LockJournalRecord.Item(from: $0, to: $0 + ".n62lock", mode: .inPlace) }
        let locking = try LockJournalRecord.transition(
            .lock, items: items, device: "phone", time: Date(timeIntervalSince1970: 1_800_000_000))
        await server.put(locking.relativePath, try encoded(locking))
        for name in names {
            await server.put(name + ".n62lock", cipher)
            await server.remove(name)
        }

        let report = try await mac.sync()
        #expect(Set(report.lockErased) == Set(names))
        #expect(report.failed.isEmpty)
        #expect(await mac.local.data("Secret.md") == nil)
    }

    @Test func realDeletionsOfManyFilesAreStillAMassDeletion() async throws {
        let mac = device("Mac")
        let names = (1...12).map { "n\($0).md" }
        for name in names { await mac.local.put(name, "text \(name)\n") }
        try await mac.sync()
        for name in names { await server.remove(name) }
        await #expect(throws: SyncError.suspiciousRemoteDeletion(missing: 12, known: 12)) {
            try await mac.sync()
        }
    }

    /// The Mac locked `Secret.md` offline; another device uploaded an edit of it meanwhile.
    private func ownLockWithRemoteEdit(on mac: TestDevice) async throws {
        await mac.local.put("Secret.md", "one\n")
        try await mac.sync()
        try await lock(mac, "Secret.md", as: "mac")
        await server.put("Secret.md", "edited elsewhere\n")
    }

    @Test(arguments: [ConflictResolution.keepMine, ConflictResolution.keepRemote])
    func theVersionsOfALockStartedHereKeepTheirOrigin(_ choice: ConflictResolution) async throws {
        let mac = device("Mac")
        try await ownLockWithRemoteEdit(on: mac)
        try await mac.sync()
        let conflict = try #require(try await mac.engine.conflicts().first)
        let detail = try await mac.engine.detail(of: conflict.id)
        // "Mine" is the locked note of this device, "remote" the edit of the other one.
        #expect(detail.local == cipher)
        #expect(detail.remote == encrypted("edited elsewhere\n"))
        // What the files hold now follows the same ownership: "mine" is the locked note, not the copy of the edit.
        #expect(detail.currentLocal == cipher)
        #expect(detail.currentCopy == encrypted("edited elsewhere\n"))
        try await mac.engine.resolve(conflict.id, with: choice)
        let editKept = await mac.local.data(conflict.path) != nil
        // "Keep mine" drops the other device's edit, "keep remote" keeps it; the locked note is never touched.
        #expect(editKept == (choice == .keepRemote))
        #expect(await mac.local.data("Secret.md.n62lock") == cipher)
        try await mac.engine.undoResolution(of: conflict.id)
        #expect(await mac.local.data(conflict.path) == encrypted("edited elsewhere\n"))
    }

    @Test func aRefusedDeletionDoesNotPreserveTheRemoteEditAgainOnEveryRun() async throws {
        let hooks = AdapterHooks()
        let refusing = DeleteRefusingAdapter(base: InMemorySyncAdapter(server: server, hooks: hooks))
        let mac = TestDevice("Mac", clock: clock, adapter: refusing, hooks: hooks, lock: support("mac"))
        try await ownLockWithRemoteEdit(on: mac)
        try await mac.sync()
        try await mac.sync()
        try await mac.sync()
        let open = try await mac.engine.conflicts()
        #expect(open.count == 1)
        let copies = await mac.local.paths().filter { $0.contains("konflikt") }
        #expect(copies.count == 1)
        #expect(await mac.local.data("Secret.md") == nil)
    }
}

/// A server that refuses to delete readable notes.
private struct DeleteRefusingAdapter: SyncAdapter {
    let base: InMemorySyncAdapter
    var identifier: String { base.identifier }
    var capabilities: SyncCapabilities { base.capabilities }

    func list(since token: String?) async throws -> RemoteListing { try await base.list(since: token) }
    func stat(_ path: String) async throws -> RemoteFileInfo? { try await base.stat(path) }
    func read(_ path: String) async throws -> RemoteFile { try await base.read(path) }
    func write(_ path: String, data: Data, condition: WriteCondition) async throws -> RemoteFileInfo {
        try await base.write(path, data: data, condition: condition)
    }
    func move(from source: String, to destination: String) async throws -> RemoteFileInfo {
        try await base.move(from: source, to: destination)
    }
    func delete(_ path: String, ifVersion version: String?) async throws {
        if path.hasSuffix(".md") { throw SyncAdapterError.rejected(path) }
        try await base.delete(path, ifVersion: version)
    }
}
