import Foundation
@_spi(Testing) import LockKit
import Testing
import VaultKit

@testable import SyncKit

/// The lock transitions of other devices (`docs/16-zamcene-poznamky.md`): a lock on one device must not become a
/// deletion and a readable conflict on another.
@Suite struct LockJournalSyncTests {
    let server = InMemoryRemoteServer()
    let clock = TestClock()

    /// A real container of a throw-away key: the engine checks the header and the key id of what it is told is a
    /// locked file.
    struct ThrowAwayKey: Sendable {
        let kid: String
        let cipher: Data

        init() throws {
            let created = try LockKeyFile.create(
                password: "pw", withRecovery: false,
                kdf: KDFParameters(iterations: 1, salt: Data(repeating: 7, count: 16)), policy: .testing,
                random: SystemLockRandom())
            kid = created.file.kid
            cipher = try LockedFile.encrypt(Data("secret".utf8), to: created.unlocked.publicKey)
        }
    }

    let throwAway: ThrowAwayKey

    init() throws {
        throwAway = try ThrowAwayKey()
    }

    private var cipher: Data { throwAway.cipher }

    private func support(_ device: String, encrypting: Bool = true, holdsKey: Bool = true) -> SyncLockSupport {
        let kid = throwAway.kid
        return SyncLockSupport(
            deviceID: device,
            encrypt: { encrypting ? Data("ENC:".utf8) + Data($0.reversed()) : nil },
            hasKey: { holdsKey && $0 == kid })
    }

    private func device(
        _ name: String, encrypting: Bool = true, holdsKey: Bool = true, journal: Bool = true
    ) -> TestDevice {
        TestDevice(
            name, server: server, clock: clock,
            lock: journal ? support(name.lowercased(), encrypting: encrypting, holdsKey: holdsKey) : nil)
    }

    typealias Entry = (path: String, data: Data)
    typealias Mode = LockJournalRecord.Mode

    private func record(_ from: String, _ to: String, by writer: String, mode: Mode = .inPlace) throws -> Entry {
        let record = try LockJournalRecord.transition(
            .lock, items: [.init(from: from, to: to, mode: mode)], device: writer,
            time: Date(timeIntervalSince1970: 1_800_000_000))
        return (record.relativePath, try encoded(record))
    }

    private func encoded(_ record: LockJournalRecord) throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(record)
    }

    /// What the locking device does: encrypts in place and writes the journal record first.
    private func lock(_ phone: TestDevice, _ path: String, as writer: String) async throws {
        let entry = try record(path, path + ".n62lock", by: writer)
        await phone.local.put(entry.path, entry.data)
        clock.advance(by: 10)
        await phone.local.put(path + ".n62lock", cipher)
        await phone.local.remove(path)
    }

    @Test func aLockedNoteIsNeitherTrashedNorKeptReadableOnTheOtherDevice() async throws {
        let mac = device("Mac")
        let phone = device("Phone")
        await mac.local.put("Secret.md", "readable text\n")
        try await mac.sync()
        try await phone.sync()
        #expect(await phone.local.text("Secret.md") == "readable text\n")

        try await lock(phone, "Secret.md", as: "phone")
        try await phone.sync()
        let report = try await mac.sync()

        #expect(await mac.local.text("Secret.md") == nil)
        #expect(await mac.local.data("Secret.md.n62lock") == cipher)
        #expect(report.lockErased == ["Secret.md"])
        #expect(report.conflicts.isEmpty)
        #expect(await mac.local.trashed.isEmpty)
        #expect(await mac.local.erased == ["Secret.md"])
        #expect(await mac.history.records.allSatisfy { $0.path != "Secret.md" || $0.reason == .saved })
    }

    @Test func aChangeMadeMeanwhileIsKeptAsAnEncryptedCopyNeverReadable() async throws {
        let mac = device("Mac")
        let phone = device("Phone")
        await mac.local.put("Secret.md", "one\n")
        try await mac.sync()
        try await phone.sync()
        try await lock(phone, "Secret.md", as: "phone")
        try await phone.sync()

        await mac.edit("Secret.md", "edited on the Mac\n")
        let report = try await mac.sync()

        #expect(await mac.local.text("Secret.md") == nil)
        #expect(report.conflicts.count == 1)
        let copy = try #require(report.conflicts.first?.copyPath)
        #expect(copy.hasSuffix(".md.n62lock"))
        // It is in the persistent conflict list too (the badge and the window read it), with encrypted versions only.
        let open = try await mac.engine.conflicts()
        #expect(open.count == 1 && open.first?.path == copy && open.first?.copyPath == "Secret.md.n62lock")
        let conflictID = try #require(open.first).id
        let detail = try await mac.engine.detail(of: conflictID)
        let cipherEdit = Data("ENC:".utf8) + Data(Data("edited on the Mac\n".utf8).reversed())
        #expect(detail.local == cipherEdit && detail.remote == cipher)
        #expect(await mac.local.text(copy) == "ENC:" + String("edited on the Mac\n".reversed()))
        // Nothing readable reached the server.
        for path in await server.paths() { #expect(await server.text(path)?.contains("edited on the Mac") != true) }
    }

    @Test func withoutTheKeyTheChangedFileWaitsAndIsNeverUploaded() async throws {
        let mac = device("Mac", encrypting: false)
        let phone = device("Phone")
        await mac.local.put("Secret.md", "one\n")
        try await mac.sync()
        try await phone.sync()
        try await lock(phone, "Secret.md", as: "phone")
        try await phone.sync()
        await mac.edit("Secret.md", "edited\n")

        let report = try await mac.sync()
        #expect(report.lockDeferred == ["Secret.md"])
        #expect(await mac.local.text("Secret.md") == "edited\n")
        #expect(await server.text("Secret.md") == nil)
        #expect(report.uploaded.contains("Secret.md") == false)
    }

    @Test func aRecordWhoseEncryptedFileIsNotOnTheServerChangesNothing() async throws {
        let mac = device("Mac")
        await mac.local.put("Secret.md", "one\n")
        try await mac.sync()
        let entry = try record("Secret.md", "Secret.md.n62lock", by: "phone")
        await server.put(entry.path, entry.data)

        let report = try await mac.sync()
        #expect(report.lockErased.isEmpty)
        #expect(await mac.local.text("Secret.md") == "one\n")
    }

    @Test func aCopyTransitionLeavesTheOriginalAlone() async throws {
        let mac = device("Mac")
        await mac.local.put("pic.png", "PNG")
        try await mac.sync()
        let entry = try record("pic.png", "pic.png.n62lock", by: "phone", mode: .copy)
        await server.put(entry.path, entry.data)
        await server.put("pic.png.n62lock", cipher)

        let report = try await mac.sync()
        #expect(report.lockErased.isEmpty)
        #expect(await mac.local.text("pic.png") == "PNG")
        #expect(await mac.local.data("pic.png.n62lock") == cipher)
    }

    @Test func theRecordsAreSynchronizedAndAcknowledgedOnce() async throws {
        let mac = device("Mac")
        let phone = device("Phone")
        await mac.local.put("Secret.md", "one\n")
        try await mac.sync()
        try await phone.sync()
        try await lock(phone, "Secret.md", as: "phone")
        try await phone.sync()
        try await mac.sync()

        let ackPath = LockJournalAcks.path(device: "mac")
        let ack = try #require(await mac.local.data(ackPath))
        #expect(String(bytes: ack, encoding: .utf8)?.contains("processed") == true)
        #expect(await server.text(ackPath) != nil)  // it travels to the other devices like a record
        let again = try await mac.sync()
        #expect(again.lockErased.isEmpty && again.lockJournalFailures.isEmpty)
    }

    @Test func theVaultStoreHandsOverOnlyTheJournalFilesAndOnlyOnRequest() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("journal-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let vault = try Vault.open(at: directory)
        let record = ".note62/lock-journal/20261212T101500Z-mac-\(UUID().uuidString.lowercased()).json"
        let on = VaultLocalStore(vault: vault, syncsLockJournal: true)
        let off = VaultLocalStore(vault: vault)

        #expect(try await on.write(Data("{}".utf8), to: record, expectedHash: nil))
        #expect(try await on.write(Data("{}".utf8), to: ".note62/lock-journal/acks/mac.json", expectedHash: nil))
        #expect(try await on.write(Data("x".utf8), to: "a.md", expectedHash: nil))
        await #expect(throws: (any Error).self) {
            _ = try await on.write(Data("x".utf8), to: ".note62/lock-keys/secret.json", expectedHash: nil)
        }
        await #expect(throws: (any Error).self) {
            _ = try await on.write(Data("x".utf8), to: ".note62/lock-journal/../key.json", expectedHash: nil)
        }
        #expect(
            try await on.scan().map(\.path).sorted() == [".note62/lock-journal/acks/mac.json", record, "a.md"].sorted())
        #expect(try await off.scan().map(\.path) == ["a.md"])
        #expect(on.isIgnored(record) == false && off.isIgnored(record))
        #expect(try await on.read(record) == Data("{}".utf8))
        // Removing a journal file leaves no copy in the vault trash; a readable file is erased the same way.
        try await on.trash(record)
        try await on.erase("a.md")
        #expect(try await on.scan().map(\.path) == [".note62/lock-journal/acks/mac.json"])
        #expect(!FileManager.default.fileExists(atPath: directory.appendingPathComponent(".trash").path))
    }

    /// A record written by hand, as somebody with access to the server could.
    private func forged(from: String, to: String, id: String = UUID().uuidString.lowercased()) -> Entry {
        let name = "20270115T080000Z-evil-\(id).json"
        let json = """
            {"version":1,"id":"\(id)","kind":"transition","time":"2027-01-15T08:00:00Z","device":"evil","direction":"lock",\
            "items":[{"from":"\(from)","to":"\(to)","mode":"inPlace","isAttachment":false}]}
            """
        return (".note62/lock-journal/" + name, Data(json.utf8))
    }

    @Test func aForgedRecordNeverErasesAReadableFile() async throws {
        // Unrelated target, and a target that is not a lock container: the file is handled as an ordinary deletion
        // (into the trash, recoverable), never erased for good.
        for (name, target, content) in [
            ("Keep.md", "Other.md.n62lock", cipher), ("Keep2.md", "Keep2.md.n62lock", Data("not a container".utf8)),
        ] {
            let mac = device("Mac-\(name)")
            await mac.local.put(name, "important\n")
            try await mac.sync()
            let entry = forged(from: name, to: target)
            await server.put(entry.path, entry.data)
            await server.put(target, content)
            await server.remove(name)

            let report = try await mac.sync()
            let erased = await mac.local.erased
            let trashed = await mac.local.trashed
            #expect(erased.isEmpty && report.lockErased.isEmpty)
            #expect(trashed.map(\.path) == [name])
        }
    }

    @Test func withoutTheKeyOfTheLockTheReadableFileStays() async throws {
        let mac = device("Mac", holdsKey: false)
        let phone = device("Phone")
        await mac.local.put("Secret.md", "one\n")
        try await mac.sync()
        try await phone.sync()
        try await lock(phone, "Secret.md", as: "phone")
        try await phone.sync()

        let report = try await mac.sync()
        #expect(report.lockErased.isEmpty && report.lockDeferred == ["Secret.md"])
        #expect(await mac.local.text("Secret.md") == "one\n")
        let trashed = await mac.local.trashed
        let erased = await mac.local.erased
        #expect(trashed.isEmpty && erased.isEmpty)
        #expect(await server.text("Secret.md") == nil)  // it is not uploaded again
        // Later runs keep waiting instead of deleting.
        try await mac.sync()
        #expect(await mac.local.text("Secret.md") == "one\n")
    }

    @Test func aTransitionTheOtherDeviceHasNotFinishedIsLeftAloneAndAppliedOnce() async throws {
        let mac = device("Mac")
        await mac.local.put("Secret.md", "one\n")
        try await mac.sync()
        // The other device wrote the record and the encrypted file but has not removed the readable one yet.
        let entry = try record("Secret.md", "Secret.md.n62lock", by: "phone")
        await server.put(entry.path, entry.data)
        await server.put("Secret.md.n62lock", cipher)
        for _ in 0..<3 {
            let report = try await mac.sync()
            #expect(report.lockErased.isEmpty)
            #expect(await mac.local.text("Secret.md") == "one\n")
        }
        #expect(await mac.local.erased.isEmpty)
        // Now it is finished.
        await server.remove("Secret.md")
        let done = try await mac.sync()
        #expect(done.lockErased == ["Secret.md"])
        // The record is acknowledged: the same record is not applied again, even if a readable file comes back.
        await mac.local.put("Secret.md", "typed again\n")
        let again = try await mac.sync()
        #expect(again.lockErased.isEmpty)
        #expect(await mac.local.text("Secret.md") == "typed again\n")
    }

    @Test func theDeletionArrivingBeforeTheEncryptedFileDoesNotTrashTheReadableOne() async throws {
        let mac = device("Mac")
        await mac.local.put("Secret.md", "one\n")
        try await mac.sync()
        let entry = try record("Secret.md", "Secret.md.n62lock", by: "phone")
        await server.put(entry.path, entry.data)
        await server.remove("Secret.md")  // the encrypted file is not there (yet)

        let report = try await mac.sync()
        #expect(report.lockDeferred == ["Secret.md"] && report.deletedLocal.isEmpty)
        #expect(await mac.local.text("Secret.md") == "one\n")
        #expect(await mac.local.trashed.isEmpty)
        #expect(await mac.history.records.filter { $0.path == "Secret.md" }.allSatisfy { $0.reason == .saved })

        await server.put("Secret.md.n62lock", cipher)
        let later = try await mac.sync()
        #expect(later.lockErased == ["Secret.md"])
        #expect(await mac.local.trashed.isEmpty)
    }

    @Test func aDeviceRegistersItselfWithAnEmptyAcknowledgement() async throws {
        let mac = device("Mac")
        await mac.local.put("a.md", "one\n")
        try await mac.sync()
        let ack = try #require(await mac.local.data(LockJournalAcks.path(device: "mac")))
        #expect(LockJournalAcks.processed(in: ack, device: "mac").isEmpty)
        #expect(await server.data(LockJournalAcks.path(device: "mac")) != nil)
    }

    @Test func withoutSupportTheJournalIsLeftAlone() async throws {
        let mac = device("Mac", journal: false)
        let entry = try record("a.md", "a.md.n62lock", by: "phone")
        await server.put(entry.path, entry.data)
        let report = try await mac.sync()
        #expect(await mac.local.data(entry.path) == nil)
        #expect(report.failed.isEmpty)
    }

    /// A forged record that points at a real container (a copy of any locked file) and a deleted readable file.
    private func forgedLock(_ name: String, device mac: TestDevice, content: String = "important\n") async throws {
        await mac.local.put(name, content)
        try await mac.sync()
        let entry = forged(from: name, to: name + ".n62lock")
        await server.put(entry.path, entry.data)
        await server.put(name + ".n62lock", cipher)
        await server.remove(name)
    }

    private func encrypted(_ text: String) -> Data { Data("ENC:".utf8) + Data(Data(text.utf8).reversed()) }

    @Test func aFileErasedBecauseOfARecordIsKeptEncryptedInTheLocalBackup() async throws {
        let mac = device("Mac")
        try await forgedLock("Keep.md", device: mac)

        let report = try await mac.sync()
        #expect(report.lockErased == ["Keep.md"])
        #expect(await mac.local.text("Keep.md") == nil)
        let copies = await mac.local.erasedCopies
        #expect(copies.map(\.path) == ["Keep.md"])
        // The backup is the content, encrypted with the public key: never readable.
        #expect(copies.first?.data == encrypted("important\n"))
    }

    @Test func aFileStaysWhenItsBackupCannotBeWritten() async throws {
        let mac = device("Mac")
        try await forgedLock("Keep.md", device: mac)
        await mac.local.setFailsErasedCopies(true)

        let report = try await mac.sync()
        #expect(report.lockErased.isEmpty && report.lockDeferred == ["Keep.md"])
        #expect(await mac.local.text("Keep.md") == "important\n")
        let erased = await mac.local.erased
        let trashed = await mac.local.trashed
        #expect(erased.isEmpty && trashed.isEmpty)
        #expect(await server.text("Keep.md") == nil)  // and it is not uploaded readable

        // The backup works again: the next run finishes the job.
        await mac.local.setFailsErasedCopies(false)
        let later = try await mac.sync()
        #expect(later.lockErased == ["Keep.md"])
        #expect(await mac.local.erasedCopies.count == 1)
    }

    @Test func theBackupOfAnErasedFileIsRemovedAfterThirtyDays() async throws {
        let mac = device("Mac")
        try await forgedLock("Keep.md", device: mac)
        try await mac.sync()
        #expect(await mac.local.erasedCopies.count == 1)

        clock.advance(by: 29 * 24 * 3600)
        try await mac.sync()
        #expect(await mac.local.erasedCopies.count == 1)
        clock.advance(by: 2 * 24 * 3600)
        try await mac.sync()
        #expect(await mac.local.erasedCopies.isEmpty)
    }

    @Test func aFileWithoutABaseIsHeldAndTheRecordIsNotAcknowledged() async throws {
        // After a reset of the synchronization state the file is not known to be the one that was locked: it is not
        // uploaded readable next to its encrypted twin, and not erased either.
        let mac = device("Mac")
        await mac.local.put("Secret.md", "typed here\n")
        let entry = try record("Secret.md", "Secret.md.n62lock", by: "phone")
        await server.put(entry.path, entry.data)
        await server.put("Secret.md.n62lock", cipher)

        let report = try await mac.sync()
        #expect(report.lockDeferred == ["Secret.md"] && report.lockErased.isEmpty)
        #expect(await mac.local.text("Secret.md") == "typed here\n")
        #expect(await server.text("Secret.md") == nil)
        let ack = try #require(await mac.local.data(LockJournalAcks.path(device: "mac")))
        #expect(LockJournalAcks.processed(in: ack, device: "mac").isEmpty)
    }

    @Test func anItemTheOtherDeviceCancelledIsNeverErased() async throws {
        let mac = device("Mac")
        await mac.local.put("Secret.md", "one\n")
        try await mac.sync()
        let transition = try LockJournalRecord.transition(
            .lock, items: [.init(from: "Secret.md", to: "Secret.md.n62lock")], device: "phone",
            time: Date(timeIntervalSince1970: 1_800_000_000))
        let cancel = try LockJournalRecord.cancel(
            transition.items, of: transition.id, device: "phone", time: Date(timeIntervalSince1970: 1_800_000_005))
        for record in [transition, cancel] { await server.put(record.relativePath, try encoded(record)) }
        await server.put("Secret.md.n62lock", cipher)

        try await mac.sync()
        // Later the user deletes the note on the other device: an ordinary deletion (the trash), not an erasure.
        await server.remove("Secret.md")
        let report = try await mac.sync()
        #expect(report.lockErased.isEmpty && report.lockDeferred.isEmpty)
        let erased = await mac.local.erased
        let trashed = await mac.local.trashed
        #expect(erased.isEmpty)
        #expect(trashed.map(\.path) == ["Secret.md"])
        let copies = await mac.local.erasedCopies
        #expect(copies.isEmpty)
    }

    @Test func aRecordDatedInTheFutureHoldsTheFileForTheWaitWindowOnly() async throws {
        let mac = device("Mac")
        await mac.local.put("Secret.md", "one\n")
        try await mac.sync()
        let tenYears: Double = 10 * 365 * 24 * 3600
        let transition = try LockJournalRecord.transition(
            .lock, items: [.init(from: "Secret.md", to: "Secret.md.n62lock")], device: "phone",
            time: Date(timeIntervalSince1970: clock.now + tenYears))
        await server.put(transition.relativePath, try encoded(transition))
        await server.remove("Secret.md")  // its encrypted twin never arrives

        let first = try await mac.sync()
        #expect(first.lockDeferred == ["Secret.md"])
        let before = await mac.local.trashed
        #expect(before.isEmpty)

        // The window counts from when this device first had the record, not from the date the record claims.
        clock.advance(by: 8 * 24 * 3600)
        let later = try await mac.sync()
        #expect(later.lockDeferred.isEmpty)
        let after = await mac.local.trashed
        #expect(after.map(\.path) == ["Secret.md"])
    }

    @Test func aServerThatRefusesTheJournalDoesNotFailTheRun() async throws {
        let hooks = AdapterHooks()
        let mac = TestDevice(
            "Mac", clock: clock, adapter: RefusingAdapter(base: InMemorySyncAdapter(server: server, hooks: hooks)),
            hooks: hooks, lock: support("mac"))
        await mac.local.put("a.md", "one\n")
        await mac.local.put(".note62/lock-journal/20261212T101500Z-mac-\(UUID().uuidString.lowercased()).json", "{}")
        let report = try await mac.sync()
        #expect(report.failed.isEmpty)
        #expect(report.uploaded == ["a.md"])
        #expect(!report.lockJournalFailures.isEmpty)
    }
}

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

/// A server that refuses everything under `.note62/` (as `note62d` does) with a per-request error.
private struct RefusingAdapter: SyncAdapter {
    let base: InMemorySyncAdapter
    var identifier: String { base.identifier }
    var capabilities: SyncCapabilities { base.capabilities }

    func list(since token: String?) async throws -> RemoteListing { try await base.list(since: token) }
    func stat(_ path: String) async throws -> RemoteFileInfo? { try await base.stat(path) }
    func read(_ path: String) async throws -> RemoteFile { try await base.read(path) }
    func write(_ path: String, data: Data, condition: WriteCondition) async throws -> RemoteFileInfo {
        if path.hasPrefix(".note62/") { throw SyncAdapterError.rejected(path) }
        return try await base.write(path, data: data, condition: condition)
    }
    func move(from source: String, to destination: String) async throws -> RemoteFileInfo {
        try await base.move(from: source, to: destination)
    }
    func delete(_ path: String, ifVersion version: String?) async throws {
        try await base.delete(path, ifVersion: version)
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
