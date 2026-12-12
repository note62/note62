import Foundation
@_spi(Testing) import LockKit
import Testing
import VaultKit

@testable import SyncKit

// Lock journal: a transition of another device that is not finished, conflicts and failed downloads.
extension LockJournalSyncTests {
    @Test func theChangeTokenStaysWhereItIsWhenARecordCannotBeDownloaded() async throws {
        let hooks = AdapterHooks()
        let refusal = RefusalSwitch()
        let refusing = JournalReadRefusingAdapter(
            base: InMemorySyncAdapter(server: server, capabilities: [.conditionalWrite, .changeToken], hooks: hooks),
            refusal: refusal)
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

        // The download works again: the record arrives and the token moves.
        refusal.refuses = false
        let later = try await mac.sync()
        #expect(later.lockJournalFailures.isEmpty)
        let record = await mac.local.data(entry.path)
        #expect(record != nil)
        let moved = await mac.storage.state?.remoteToken
        #expect(moved != before)
    }

    /// A conflict of a locked note: the Mac edited `Secret.md`, the phone locked it.
    private func lockConflict() async throws -> LockConflictSetup {
        let mac = device("Mac")
        let phone = device("Phone")
        await mac.local.put("Secret.md", "one\n")
        try await mac.sync()
        try await phone.sync()
        try await lock(phone, "Secret.md", as: "phone")
        try await phone.sync()
        await mac.edit("Secret.md", "edited on the Mac\n")
        let report = try await mac.sync()
        let copy = try #require(report.conflicts.first?.copyPath)
        let open = try await mac.engine.conflicts()
        #expect(open.count == 1 && open.first?.isLockConflict == true)
        return LockConflictSetup(mac: mac, id: try #require(open.first).id, copy: copy)
    }

    /// Nothing readable is on the Mac, whatever the choice was.
    private func expectNoReadableFile(_ mac: TestDevice) async {
        for (path, item) in await mac.local.files {
            #expect(String(data: item.data, encoding: .utf8)?.contains("edited on the Mac") != true, "\(path)")
        }
        #expect(await mac.local.text("Secret.md") == nil)
    }

    @Test func keepingMineLeavesTheEditAsAnEncryptedNoteAndTheLockedNoteWhereItIs() async throws {
        let setup = try await lockConflict()
        let (mac, id, copy) = (setup.mac, setup.id, setup.copy)
        try await mac.engine.resolve(id, with: .keepMine)
        #expect(await mac.local.data("Secret.md.n62lock") == cipher)
        let edit = await mac.local.data(copy)
        #expect(edit != nil)
        let trashed = await mac.local.trashed
        #expect(trashed.isEmpty)
        await expectNoReadableFile(mac)
    }

    @Test func keepingTheRemoteMovesOnlyTheCopyOfTheEditToTheTrashAndCanBeUndone() async throws {
        let setup = try await lockConflict()
        let (mac, id, copy) = (setup.mac, setup.id, setup.copy)
        try await mac.engine.resolve(id, with: .keepRemote)
        #expect(await mac.local.data("Secret.md.n62lock") == cipher, "the locked note stays where it is")
        #expect(await mac.local.data(copy) == nil)
        let trashed = await mac.local.trashed
        #expect(trashed.map(\.path) == [copy])
        #expect(trashed.first?.data == encrypted("edited on the Mac\n"), "the trash holds the encrypted edit only")
        await expectNoReadableFile(mac)
        // Undone: the edit is back, the locked note was never touched.
        try await mac.engine.undoResolution(of: id)
        #expect(await mac.local.data(copy) == encrypted("edited on the Mac\n"))
        #expect(await mac.local.data("Secret.md.n62lock") == cipher)
    }

    @Test func keepingBothChangesNothingAndACustomTextIsRefused() async throws {
        let setup = try await lockConflict()
        let (mac, id, copy) = (setup.mac, setup.id, setup.copy)
        await #expect(throws: ConflictError.notForLockedNote(copy)) {
            try await mac.engine.resolve(id, with: .custom(Data("readable".utf8)))
        }
        try await mac.engine.resolve(id, with: .keepBoth)
        #expect(await mac.local.data("Secret.md.n62lock") == cipher)
        #expect(await mac.local.data(copy) == encrypted("edited on the Mac\n"))
        let trashed = await mac.local.trashed
        #expect(trashed.isEmpty)
        await expectNoReadableFile(mac)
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

/// The device with an open conflict of a locked note, its id and the encrypted copy of the edit.
struct LockConflictSetup {
    let mac: TestDevice
    let id: String
    let copy: String
}

/// Lets a test turn the refusal of the journal records on and off.
final class RefusalSwitch: @unchecked Sendable {
    private let lock = NSLock()
    private var on = true
    var refuses: Bool {
        get { lock.withLock { on } }
        set { lock.withLock { on = newValue } }
    }
}

/// A server that refuses to hand out the journal records (a per-file error, not one of the run).
private struct JournalReadRefusingAdapter: SyncAdapter {
    let base: InMemorySyncAdapter
    let refusal: RefusalSwitch
    var identifier: String { base.identifier }
    var capabilities: SyncCapabilities { base.capabilities }

    func list(since token: String?) async throws -> RemoteListing { try await base.list(since: token) }
    func stat(_ path: String) async throws -> RemoteFileInfo? { try await base.stat(path) }
    func read(_ path: String) async throws -> RemoteFile {
        if refusal.refuses && path.hasPrefix(".note62/lock-journal/") && !path.contains("/acks/") {
            throw SyncAdapterError.rejected(path)
        }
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
