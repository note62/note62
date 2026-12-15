import Foundation
@_spi(Testing) import LockKit
import Testing
import VaultKit

@testable import SyncKit

/// The mass-deletion guards in both directions of a lock, and a server that cannot refuse a changed deletion.
extension LockJournalSyncTests {
    @Test func unlockingANoteWithManyAttachmentsIsNotAMassDeletionOnTheOtherDevice() async throws {
        let mac = device("Mac")
        let names = ["Secret.md"] + (1...10).map { "attachments/a\($0).png" }
        for name in names { await mac.local.put(name + ".n62lock", cipher) }
        try await mac.sync()
        // The other device decrypted everything for good: eleven encrypted paths became eleven readable ones.
        let items = names.map { LockJournalRecord.Item(from: $0 + ".n62lock", to: $0, mode: .inPlace) }
        let unlocking = try LockJournalRecord.transition(
            .unlock, items: items, device: "phone", time: Date(timeIntervalSince1970: 1_800_000_000))
        await server.put(unlocking.relativePath, try encoded(unlocking))
        for name in names {
            await server.put(name, "plain \(name)\n")
            await server.remove(name + ".n62lock")
        }

        let report = try await mac.sync()
        #expect(report.failed.isEmpty)
        for name in names {
            #expect(await mac.local.text(name) == "plain \(name)\n")
            #expect(await mac.local.data(name + ".n62lock") == nil)
        }
    }

    @Test func realDeletionsOfManyLockedFilesAreStillAMassDeletion() async throws {
        let mac = device("Mac")
        let names = (1...12).map { "n\($0).md.n62lock" }
        for name in names { await mac.local.put(name, cipher) }
        try await mac.sync()
        for name in names { await server.remove(name) }
        await #expect(throws: SyncError.suspiciousRemoteDeletion(missing: 12, known: 12)) {
            try await mac.sync()
        }
    }

    @Test func aReadableUploadAfterTheLockWasSynchronizedStaysEncryptedHere() async throws {
        let mac = device("Mac")
        await mac.local.put("Secret.md", "one\n")
        try await mac.sync()
        try await lock(mac, "Secret.md", as: "mac")
        try await mac.sync()  // the lock is uploaded, the base of the readable note is gone
        await server.put("Secret.md", "late edit\n")  // another device uploads after the source was deleted

        try await mac.sync()
        #expect(await mac.local.text("Secret.md") == nil)
        #expect(await server.data("Secret.md") == nil)
        var kept: [Data] = []
        for path in await mac.local.paths() where path.contains("konflikt") {
            if let data = await mac.local.data(path) { kept.append(data) }
        }
        #expect(kept.contains(encrypted("late edit\n")))
    }

    @Test func anEditWithARacyVersionIsPreservedAgainWhenTheDeletionWasRefused() async throws {
        let hooks = AdapterHooks()
        let adapter = RacyRefusingAdapter(base: InMemorySyncAdapter(server: server, hooks: hooks))
        let mac = TestDevice("Mac", clock: clock, adapter: adapter, hooks: hooks, lock: support("mac"))
        await mac.local.put("Secret.md", "one\n")
        try await mac.sync()
        try await lock(mac, "Secret.md", as: "mac")
        await server.put("Secret.md", "first edit\n")
        try await mac.sync()  // the racy version is only noted
        try await mac.sync()  // it stayed: the edit is preserved, the deletion is refused
        // Another edit with the same (colliding) version arrives before the retry.
        await server.put("Secret.md", "second edit\n")
        try await mac.sync()
        try await mac.sync()
        var kept: [Data] = []
        for path in await mac.local.paths() where path.contains("konflikt") {
            if let data = await mac.local.data(path) { kept.append(data) }
        }
        #expect(kept.contains(encrypted("first edit\n")))
        #expect(kept.contains(encrypted("second edit\n")), "the second edit is not lost behind the first copy")
    }

    @Test func aRacyVersionIsNotDeletedUntilTheSameContentStayedForTheWindow() async throws {
        let hooks = AdapterHooks()
        let adapter = RacyRefusingAdapter(base: InMemorySyncAdapter(server: server, hooks: hooks), refusesDelete: false)
        let mac = TestDevice("Mac", clock: clock, adapter: adapter, hooks: hooks, lock: support("mac"))
        await mac.local.put("Secret.md", "one\n")
        try await mac.sync()
        try await lock(mac, "Secret.md", as: "mac")
        await server.put("Secret.md", "first edit\n")
        try await mac.sync()
        #expect(await server.data("Secret.md") == Data("first edit\n".utf8), "first sight: nothing is deleted")
        #expect(await mac.local.paths().filter { $0.contains("konflikt") }.isEmpty)
        // Another write of the same size keeps the version: the newer content is never deleted unseen.
        await server.put("Secret.md", "other edit\n")
        try await mac.sync()
        #expect(await server.data("Secret.md") == Data("other edit\n".utf8))
        try await mac.sync()
        #expect(await server.data("Secret.md") == nil)
        var kept: [Data] = []
        for path in await mac.local.paths() where path.contains("konflikt") {
            if let data = await mac.local.data(path) { kept.append(data) }
        }
        #expect(kept == [encrypted("other edit\n")])
    }

    @Test func aReadableUploadAfterTheLockOfAnotherDeviceWasAppliedStaysEncrypted() async throws {
        let mac = device("Mac")
        let phone = device("Phone")
        await mac.local.put("Secret.md", "one\n")
        try await mac.sync()
        try await phone.sync()
        try await lock(phone, "Secret.md", as: "phone")
        try await phone.sync()
        try await mac.sync()  // applied and acknowledged: the readable file is gone here, with its base
        #expect(await mac.local.text("Secret.md") == nil)
        // An offline device uploads a readable edit of the original path afterwards.
        await server.put("Secret.md", "late edit\n")

        try await mac.sync()
        #expect(await mac.local.text("Secret.md") == nil, "never downloaded readable")
        #expect(await server.data("Secret.md") == nil)
        var kept: [Data] = []
        for path in await mac.local.paths() where path.contains("konflikt") {
            if let data = await mac.local.data(path) { kept.append(data) }
        }
        #expect(kept.contains(encrypted("late edit\n")))
        #expect(await mac.local.trashed.isEmpty)
    }

    @Test func anUnlockThatDidNotFinishDoesNotLetALateReadableUploadIn() async throws {
        let mac = device("Mac")
        let phone = device("Phone")
        await mac.local.put("Secret.md", "one\n")
        try await mac.sync()
        try await phone.sync()
        try await lock(phone, "Secret.md", as: "phone")
        try await phone.sync()
        try await mac.sync()
        // The unlock was published, but it failed: the encrypted twin is still on the server, no readable file.
        let unlocking = try LockJournalRecord.transition(
            .unlock, items: [.init(from: "Secret.md.n62lock", to: "Secret.md", mode: .inPlace)], device: "phone",
            time: Date(timeIntervalSince1970: clock.now + 100))
        await server.put(unlocking.relativePath, try encoded(unlocking))
        #expect(await server.data("Secret.md.n62lock") != nil)
        await server.put("Secret.md", "late edit\n")  // an offline device uploads the old path
        try await mac.sync()
        #expect(await mac.local.text("Secret.md") == nil, "the note is still protected: never downloaded readable")
    }

    @Test func anEncryptedTwinTheVaultIgnoresIsNotFetchedAndTheReadableNoteStays() async throws {
        let mac = TestDevice(
            "Mac", server: server, clock: clock, lock: support("mac", encrypting: true, holdsKey: true),
            ignoringSuffixes: [".n62lock"])
        let phone = device("Phone")
        await mac.local.put("Secret.md", "one\n")
        try await mac.sync()
        try await phone.sync()
        try await lock(phone, "Secret.md", as: "phone")
        try await phone.sync()
        let report = try await mac.sync()
        #expect(await mac.local.text("Secret.md") == "one\n", "the readable note is not erased")
        #expect(await mac.local.data("Secret.md.n62lock") == nil, "the ignored twin is not downloaded")
        #expect(report.lockDeferred == ["Secret.md"])
        #expect(report.lockErased.isEmpty)
    }

    @Test func aReadableNoteRecreatedAfterAnUnlockIsNotTouchedByTheLockOfBefore() async throws {
        let mac = device("Mac")
        let phone = device("Phone")
        await mac.local.put("Secret.md", "one\n")
        try await mac.sync()
        try await phone.sync()
        try await lock(phone, "Secret.md", as: "phone")
        try await phone.sync()
        try await mac.sync()
        // The note is unlocked for good elsewhere: the readable file is back and the twin is gone.
        let unlocking = try LockJournalRecord.transition(
            .unlock, items: [.init(from: "Secret.md.n62lock", to: "Secret.md", mode: .inPlace)], device: "phone",
            time: Date(timeIntervalSince1970: clock.now + 100))
        await server.put(unlocking.relativePath, try encoded(unlocking))
        await server.put("Secret.md", "back again\n")
        await server.remove("Secret.md.n62lock")
        try await mac.sync()
        #expect(await mac.local.text("Secret.md") == "back again\n")
        #expect(await server.data("Secret.md") == Data("back again\n".utf8))
    }

    @Test func anUnlockThatArrivesOverTwoListingsIsNotAMassDeletion() async throws {
        let capabilities: SyncCapabilities = [.conditionalWrite, .changeToken]
        let mac = TestDevice("Mac", server: server, clock: clock, capabilities: capabilities)
        let names = ["Secret.md"] + (1...10).map { "attachments/a\($0).png" }
        for name in names { await mac.local.put(name + ".n62lock", cipher) }
        try await mac.sync()
        try await mac.sync()
        // First listing: the readable replacements arrive, the encrypted sources are still there.
        for name in names { await server.put(name, "plain \(name)\n") }
        try await mac.sync()
        // Second listing: only the deletions of the encrypted sources.
        for name in names { await server.remove(name + ".n62lock") }
        let report = try await mac.sync()
        #expect(report.failed.isEmpty)
        for name in names { #expect(await mac.local.text(name) == "plain \(name)\n") }
    }

    @Test func anUnlockThatIsUnderWayIsNotTakenForALateUploadOfTheLock() async throws {
        let mac = device("Mac")
        let phone = device("Phone")
        await mac.local.put("Secret.md", "one\n")
        try await mac.sync()
        try await phone.sync()
        try await lock(mac, "Secret.md", as: "mac")
        try await mac.sync()
        try await phone.sync()
        // The phone unlocks for good: the record and the readable replacement are on the server, the encrypted source
        // is not removed yet.
        let unlocking = try LockJournalRecord.transition(
            .unlock, items: [.init(from: "Secret.md.n62lock", to: "Secret.md", mode: .inPlace)], device: "phone",
            time: Date(timeIntervalSince1970: clock.now + 100))
        await server.put(unlocking.relativePath, try encoded(unlocking))
        await server.put("Secret.md", "one\n")
        let report = try await mac.sync()
        #expect(report.lockDeferred.contains("Secret.md"))
        #expect(await server.data("Secret.md") == Data("one\n".utf8), "the replacement is not deleted from the server")
        #expect(await server.data("Secret.md.n62lock") != nil)
        #expect(await mac.local.text("Secret.md") == nil, "not downloaded before the unlock is settled")
        #expect(
            await mac.local.paths().filter { $0.contains("konflikt") }.isEmpty, "no conflict copy of the replacement")
        #expect(report.conflicts.isEmpty)
        // The phone finishes: the encrypted source goes, and the readable note arrives here.
        await server.remove("Secret.md.n62lock")
        try await mac.sync()
        #expect(await mac.local.text("Secret.md") == "one\n")
        #expect(await mac.local.data("Secret.md.n62lock") == nil)
    }

    @Test func anUnlockFinishedHereIsUploaded() async throws {
        let mac = device("Mac")
        await mac.local.put("Secret.md", "one\n")
        try await mac.sync()
        try await lock(mac, "Secret.md", as: "mac")
        try await mac.sync()
        #expect(await server.data("Secret.md") == nil)
        // Unlocked for good here: the readable file is back on this device, the server has only the encrypted one.
        let unlocking = try LockJournalRecord.transition(
            .unlock, items: [.init(from: "Secret.md.n62lock", to: "Secret.md", mode: .inPlace)], device: "mac",
            time: Date(timeIntervalSince1970: clock.now + 100))
        await mac.local.put(unlocking.relativePath, try encoded(unlocking))
        await mac.local.put("Secret.md", "one\n")
        await mac.local.remove("Secret.md.n62lock")
        let report = try await mac.sync()
        #expect(report.lockDeferred.isEmpty, "not held as an unlock of another device")
        #expect(await server.data("Secret.md") == Data("one\n".utf8))
        #expect(await server.data("Secret.md.n62lock") == nil)
        #expect(await mac.local.text("Secret.md") == "one\n")
    }

    @Test func aNoteLockedAgainAfterAnUnlockIsNotHeldByTheUnlockOfBefore() async throws {
        let mac = device("Mac")
        let phone = device("Phone")
        await mac.local.put("Secret.md", "one\n")
        try await mac.sync()
        try await phone.sync()
        try await lock(mac, "Secret.md", as: "mac")
        try await mac.sync()
        // Unlocked for good elsewhere (finished), then locked again here, all within the wait window.
        let unlocking = try LockJournalRecord.transition(
            .unlock, items: [.init(from: "Secret.md.n62lock", to: "Secret.md", mode: .inPlace)], device: "phone",
            time: Date(timeIntervalSince1970: clock.now + 100))
        await server.put(unlocking.relativePath, try encoded(unlocking))
        let relocking = try LockJournalRecord.transition(
            .lock, items: [.init(from: "Secret.md", to: "Secret.md.n62lock", mode: .inPlace)], device: "mac",
            time: Date(timeIntervalSince1970: clock.now + 200))
        await mac.local.put(relocking.relativePath, try encoded(relocking))
        let report = try await mac.sync()
        #expect(report.lockDeferred.isEmpty, "the old unlock is history: nothing is held")
        #expect(await mac.local.data("Secret.md.n62lock") != nil)
    }

    @Test func aLockStartedHereWaitsWhenTheServerCannotRefuseADeletionOfAChangedSource() async throws {
        let hooks = AdapterHooks()
        let adapter = InMemorySyncAdapter(server: server, capabilities: [.changeToken], hooks: hooks)
        let mac = TestDevice("Mac", clock: clock, adapter: adapter, hooks: hooks, lock: support("mac"))
        await mac.local.put("Secret.md", "one\n")
        try await mac.sync()
        try await lock(mac, "Secret.md", as: "mac")
        await server.put("Secret.md", "edited elsewhere\n")
        // Another device writes again after the Mac read the source and before it deletes it.
        let phase = Phase()
        hooks.setInterleave { operation, path in
            guard path == "Secret.md" else { return }
            if operation == "read" { phase.markRead() }
            if operation == "stat", phase.takeWrite() { await self.server.put("Secret.md", "edited again\n") }
        }
        try await mac.sync()
        #expect(await server.data("Secret.md") == Data("edited again\n".utf8), "the newer edit must not be deleted")

        hooks.setInterleave(nil)
        try await mac.sync()
        #expect(await server.data("Secret.md") == nil)
        let kept = await mac.local.paths().filter { $0.contains("konflikt") }
        var contents: [Data] = []
        for path in kept { if let data = await mac.local.data(path) { contents.append(data) } }
        #expect(contents.contains(encrypted("edited again\n")))
    }
}

/// Lets the interleaving hook act once, after the source was read.
private final class Phase: @unchecked Sendable {
    private let lock = NSLock()
    private var read = false
    private var written = false

    func markRead() {
        lock.lock()
        read = true
        lock.unlock()
    }

    func takeWrite() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard read, !written else { return false }
        written = true
        return true
    }
}

/// A server whose versions can collide (every read says `v1`, racy) and that refuses to delete readable notes.
private struct RacyRefusingAdapter: SyncAdapter {
    let base: InMemorySyncAdapter
    var refusesDelete = true
    var identifier: String { base.identifier }
    var capabilities: SyncCapabilities { base.capabilities }

    func list(since token: String?) async throws -> RemoteListing { try await base.list(since: token) }
    func stat(_ path: String) async throws -> RemoteFileInfo? { try await base.stat(path) }
    func read(_ path: String) async throws -> RemoteFile {
        var file = try await base.read(path)
        if path.hasSuffix(".md") {
            file.info.version = "v1"
            file.info.isRacy = true
        }
        return file
    }
    func write(_ path: String, data: Data, condition: WriteCondition) async throws -> RemoteFileInfo {
        try await base.write(path, data: data, condition: condition)
    }
    func move(from source: String, to destination: String) async throws -> RemoteFileInfo {
        try await base.move(from: source, to: destination)
    }
    func delete(_ path: String, ifVersion version: String?) async throws {
        if refusesDelete, path.hasSuffix(".md") { throw SyncAdapterError.rejected(path) }
        // The versions this server reports are not the real ones: it cannot check them.
        try await base.delete(path, ifVersion: path.hasSuffix(".md") ? nil : version)
    }
}
