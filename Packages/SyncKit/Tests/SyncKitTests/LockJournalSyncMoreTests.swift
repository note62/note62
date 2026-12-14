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
        // A record of another device (of a note that is not here) appears; it cannot be downloaded.
        let entry = try record("x.md", "x.md.n62lock", by: "phone")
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

    @Test func aReadableNoteWaitsWhenTheRecordOfItsLockCannotBeDownloaded() async throws {
        let hooks = AdapterHooks()
        let refusal = RefusalSwitch()
        let refusing = JournalReadRefusingAdapter(
            base: InMemorySyncAdapter(server: server, capabilities: [.conditionalWrite, .changeToken], hooks: hooks),
            refusal: refusal)
        let mac = TestDevice("Mac", clock: clock, adapter: refusing, hooks: hooks, lock: support("mac"))
        await mac.local.put("Secret.md", "one\n")
        await mac.local.put("Edited.md", "one\n")
        try await mac.sync()
        try await mac.sync()
        // Another device locked both notes; its records cannot be downloaded here. An edit was made here meanwhile.
        await mac.local.put("Edited.md", "edited here\n")
        for name in ["Secret.md", "Edited.md"] {
            let entry = try record(name, name + ".n62lock", by: "phone")
            await server.put(entry.path, entry.data)
            await server.put(name + ".n62lock", cipher)
            await server.remove(name)
        }

        let report = try await mac.sync()
        #expect(report.failed.isEmpty && !report.lockJournalFailures.isEmpty)
        // Neither is deleted here (plain content into the trash and the history) nor uploaded readable.
        #expect(await mac.local.text("Secret.md") == "one\n")
        #expect(await mac.local.text("Edited.md") == "edited here\n")
        #expect(await server.data("Edited.md") == nil)
        #expect(Set(report.lockDeferred) == ["Secret.md", "Edited.md"])
        #expect(report.deletedLocal.isEmpty)

        // The records arrive: the lock is applied as usual.
        refusal.refuses = false
        let later = try await mac.sync()
        #expect(later.lockJournalFailures.isEmpty)
        #expect(await mac.local.text("Secret.md") == nil)
        #expect(await server.data("Edited.md") == nil)
    }

    @Test func aLockFollowedByAFinishedUnlockDoesNotHoldTheNote() async throws {
        let mac = device("Mac")
        await mac.local.put("Secret.md", "one\n")
        try await mac.sync()
        // Both records reach the Mac at once: the note was locked and unlocked again, the readable file is back.
        let locking = try LockJournalRecord.transition(
            .lock, items: [.init(from: "Secret.md", to: "Secret.md.n62lock", mode: .inPlace)], device: "phone",
            time: Date(timeIntervalSince1970: 1_800_000_000))
        let unlocking = try LockJournalRecord.transition(
            .unlock, items: [.init(from: "Secret.md.n62lock", to: "Secret.md", mode: .inPlace)], device: "phone",
            time: Date(timeIntervalSince1970: 1_800_000_100))
        await server.put(locking.relativePath, try encoded(locking))
        await server.put(unlocking.relativePath, try encoded(unlocking))
        await server.put("Secret.md", "two\n")

        let report = try await mac.sync()
        #expect(report.lockDeferred.isEmpty)
        #expect(report.lockErased.isEmpty)
        #expect(await mac.local.text("Secret.md") == "two\n")
        let ack = try #require(await mac.local.data(LockJournalAcks.path(device: "mac")))
        #expect(LockJournalAcks.processed(in: ack, device: "mac").contains(locking.id))
    }

    @Test func aLockThatIsStillRunningWhileTheNoteIsNotHereYetIsNotDownloadedReadable() async throws {
        let mac = device("Mac")  // first sync: Secret.md is not here
        let entry = try record("Secret.md", "Secret.md.n62lock", by: "phone")
        let id = try #require(LockJournalRecord.decode(entry.data, at: entry.path)).id
        await server.put(entry.path, entry.data)
        await server.put("Secret.md", "readable\n")
        await server.put("Secret.md.n62lock", cipher)

        let report = try await mac.sync()
        #expect(await mac.local.data("Secret.md") == nil)
        #expect(report.lockDeferred == ["Secret.md"])
        let first = try #require(await mac.local.data(LockJournalAcks.path(device: "mac")))
        #expect(!LockJournalAcks.processed(in: first, device: "mac").contains(id))

        // The other device removes the readable file: nothing readable was ever here, in the trash or the history.
        await server.remove("Secret.md")
        try await mac.sync()
        #expect(await mac.local.data("Secret.md") == nil)
        #expect(await mac.local.data("Secret.md.n62lock") == cipher)
        #expect(await mac.local.trashed.isEmpty)
        #expect(await mac.history.records.filter { $0.path == "Secret.md" }.isEmpty)
        let ack = try #require(await mac.local.data(LockJournalAcks.path(device: "mac")))
        #expect(LockJournalAcks.processed(in: ack, device: "mac").contains(id))
    }

    @Test func theChangeTokenStaysWhileACompletedLockIsDeferred() async throws {
        let hooks = AdapterHooks()
        let missing = RefusalSwitch()  // `refuses` stands for "the key is not here yet"
        let kid = throwAway.kid
        let support = SyncLockSupport(
            deviceID: "mac", encrypt: { Data("ENC:".utf8) + Data($0.reversed()) },
            hasKey: { !missing.refuses && $0 == kid })
        let adapter = InMemorySyncAdapter(
            server: server, capabilities: [.conditionalWrite, .changeToken], hooks: hooks)
        let mac = TestDevice("Mac", clock: clock, adapter: adapter, hooks: hooks, lock: support)
        await mac.local.put("Secret.md", "one\n")
        try await mac.sync()
        try await mac.sync()
        let before = await mac.storage.state?.remoteToken
        #expect(before != nil)
        // The other device finished the lock: the readable file is gone from the server.
        let entry = try record("Secret.md", "Secret.md.n62lock", by: "phone")
        await server.put(entry.path, entry.data)
        await server.put("Secret.md.n62lock", cipher)
        await server.remove("Secret.md")

        let held = try await mac.sync()
        #expect(held.lockDeferred == ["Secret.md"])
        #expect(await mac.storage.state?.remoteToken == before, "the deletion would not be listed again")

        missing.refuses = false
        let done = try await mac.sync()
        #expect(done.lockErased == ["Secret.md"])
        #expect(await mac.local.data("Secret.md") == nil)
    }

    @Test func aLockStartedHereKeepsAVersionUploadedMeanwhileEncryptedNotReadable() async throws {
        let mac = device("Mac")
        await mac.local.put("Secret.md", "one\n")
        try await mac.sync()
        // The Mac locks the note offline; meanwhile another device uploaded an edit of it.
        try await lock(mac, "Secret.md", as: "mac")
        await server.put("Secret.md", "edited elsewhere\n")

        let report = try await mac.sync()
        #expect(await mac.local.data("Secret.md") == nil)
        #expect(await server.data("Secret.md") == nil)
        #expect(report.conflicts.count == 1)
        let open = try await mac.engine.conflicts()
        #expect(open.count == 1 && open.first?.isLockConflict == true)
        let copy = try #require(open.first).path
        #expect(copy.hasSuffix(".n62lock"))
        #expect(await mac.local.data(copy) == encrypted("edited elsewhere\n"))
        #expect(await mac.local.data("Secret.md.n62lock") == cipher)
        // Nothing readable returns on the next runs.
        try await mac.sync()
        #expect(await mac.local.data("Secret.md") == nil)
        #expect(await server.data("Secret.md") == nil)
    }

    @Test func prunedJournalRecordsAreNotAMassDeletion() async throws {
        let mac = device("Mac")
        await mac.local.put("a.md", "one\n")
        await mac.local.put("b.md", "two\n")
        let names = (0..<20).map { ".note62/lock-journal/1700000000-phone-\(String(format: "%08d", $0)).json" }
        for name in names { await server.put(name, Data("{}".utf8)) }
        try await mac.sync()
        #expect(await mac.local.data(names[0]) != nil)
        // This device prunes them, then another device's pruning arrives from the server.
        for name in names { await mac.local.remove(name) }
        let local = try await mac.sync()
        #expect(local.failed.isEmpty)
        let other = device("Phone")
        try await other.sync()
        for name in names { await server.remove(name) }
        let remote = try await other.sync()
        #expect(remote.failed.isEmpty)
        try await mac.sync()
        #expect(await mac.local.data("a.md") != nil)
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

    @Test(.enabled(if: getuid() != 0, "root ignores permissions"))
    func aJournalFolderThatCannotBeReadFailsTheScanInsteadOfLookingEmpty() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("journal-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let journal = directory.appendingPathComponent(".note62/lock-journal")
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: journal.path)
            try? FileManager.default.removeItem(at: directory)
        }
        let vault = try Vault.open(at: directory)
        let store = VaultLocalStore(vault: vault, syncsLockJournal: true)
        let record = ".note62/lock-journal/20261212T101500Z-mac-\(UUID().uuidString.lowercased()).json"

        // No journal folder yet: there is nothing to hand over and nothing is wrong.
        let before = try await store.scan()
        #expect(before.isEmpty)

        let written = try await store.write(Data("{}".utf8), to: record, expectedHash: nil)
        #expect(written)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: journal.path)
        // The record is still there; a scan without it would make the engine delete it on the server.
        await #expect(throws: LocalScanError.self) { _ = try await store.scan() }

        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: journal.path)
        let after = try await store.scan()
        #expect(after.map(\.path) == [record])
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
