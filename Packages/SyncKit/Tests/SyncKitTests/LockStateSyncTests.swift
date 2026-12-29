import Foundation
@_spi(Testing) import LockKit
import Testing
import VaultKit

@testable import SyncKit

/// The lock state travels with the notes (`docs/16-zamcene-poznamky.md`, "Pořadí kroků synchronizace"): `locked.json`,
/// `lock-keys/` and `locked-folders/` come first, then the journal, then the transitions, then the other paths.
extension LockJournalSyncTests {
    var keyPath: String { ".note62/lock-keys/\(throwAway.kid).json" }

    /// A device whose keys are the key files in its own `.note62/lock-keys/`: `hasKey` follows the local store, so a
    /// key that a run has just downloaded counts at once, and a device that never got the file does not have it.
    func keyedDevice(
        _ name: String, adapter: (any SyncAdapter)? = nil, hooks: AdapterHooks = AdapterHooks()
    ) async -> TestDevice {
        let shelf = KeyShelf()
        let support = SyncLockSupport(
            deviceID: name.lowercased(), encrypt: { Data("ENC:".utf8) + Data($0.reversed()) },
            hasKey: { shelf.has($0) })
        let adapter = adapter ?? InMemorySyncAdapter(server: server, capabilities: .full, hooks: hooks)
        let device = TestDevice(name, clock: clock, adapter: adapter, hooks: hooks, lock: support)
        let path = keyPath
        let kid = throwAway.kid
        await device.local.setBeforeOperation { store, _ in shelf.set(kid, await store.data(path) != nil) }
        return device
    }

    /// The server as another device leaves it after it locked `Secret.md`: keys, record, encrypted file, no
    /// readable file.
    func serverAfterALock() async throws {
        await server.put(".note62/locked.json", "{\"version\":1}")
        await server.put(keyPath, "{\"kid\":\"\(throwAway.kid)\"}")
        let entry = try record("Secret.md", "Secret.md.n62lock", by: "phone")
        await server.put(entry.path, entry.data)
        await server.put("Secret.md.n62lock", cipher)
    }

    @Test func aDeviceWithoutTheKeyGetsItFirstAndThenFinishesTheLock() async throws {
        let mac = await keyedDevice("Mac")
        await mac.local.put("Secret.md", "one\n")
        try await mac.sync()
        try await serverAfterALock()
        await server.remove("Secret.md")

        let report = try await mac.sync()
        #expect(report.lockDeferred.isEmpty)
        #expect(report.lockErased == ["Secret.md"])
        #expect(await mac.local.data(keyPath) != nil)
        #expect(await mac.local.data(".note62/locked.json") != nil)
        #expect(await mac.local.data("Secret.md") == nil)
        #expect(await mac.local.trashed.isEmpty)
        #expect(await mac.history.records.filter { $0.path == "Secret.md" }.isEmpty)
    }

    @Test func aDeviceThatCannotGetTheKeyKeepsTheReadableNoteAndUploadsNothing() async throws {
        let hooks = AdapterHooks()
        let refusal = RefusalSwitch()
        let refusing = PathReadRefusingAdapter(
            base: InMemorySyncAdapter(server: server, capabilities: .full, hooks: hooks), refusal: refusal
        ) { $0.hasPrefix(".note62/lock-keys/") }
        let mac = await keyedDevice("Mac", adapter: refusing, hooks: hooks)
        await mac.local.put("Secret.md", "one\n")
        try await mac.sync()
        try await serverAfterALock()
        await server.remove("Secret.md")
        await mac.local.put("Secret.md", "edited here\n")

        let held = try await mac.sync()
        #expect(held.lockErased.isEmpty && held.deletedLocal.isEmpty)
        #expect(held.lockDeferred == ["Secret.md"])
        #expect(held.lockJournalFailures.contains { $0.path == keyPath })
        #expect(await mac.local.text("Secret.md") == "edited here\n")
        #expect(await server.data("Secret.md") == nil, "nothing is uploaded readable")
        #expect(await mac.local.trashed.isEmpty)
        #expect(await mac.local.data(keyPath) == nil)

        // The key arrives: the edit is kept encrypted next to the locked note, the readable file goes.
        refusal.refuses = false
        let later = try await mac.sync()
        #expect(later.lockDeferred.isEmpty)
        #expect(await mac.local.data(keyPath) != nil)
        #expect(await mac.local.data("Secret.md") == nil)
        #expect(await server.data("Secret.md") == nil)
    }

    @Test func theStepsRunInTheOrderOfTheDesign() async throws {
        let hooks = AdapterHooks()
        let mac = await keyedDevice("Mac", hooks: hooks)
        await mac.local.put("Secret.md", "one\n")
        try await mac.sync()
        try await serverAfterALock()
        await server.remove("Secret.md")
        await server.put("A.md", "another note\n")
        await server.put(".note62/locked-folders/0123456789abcdef.json", "{\"version\":1,\"path\":\"Private\"}")

        let reads = ReadLog()
        hooks.setInterleave { operation, path in if operation == "read" { reads.add(path) } }
        let report = try await mac.sync()
        #expect(report.lockErased == ["Secret.md"])
        let order = reads.paths
        func at(_ match: (String) -> Bool) -> Int? { order.firstIndex(where: match) }
        let keys = try #require(at { $0 == keyPath })
        let marker = try #require(at { $0.hasPrefix(".note62/locked-folders/") })
        let index = try #require(at { $0 == ".note62/locked.json" })
        let journal = try #require(at { $0.hasPrefix(".note62/lock-journal/") && !$0.contains("/acks/") })
        let twin = try #require(at { $0 == "Secret.md.n62lock" })
        let note = try #require(at { $0 == "A.md" })
        #expect(max(keys, marker, index) < journal, "\(order)")
        #expect(journal < note && journal < twin, "\(order)")
    }

    @Test func theLockStateIsSynchronizedInBothDirections() async throws {
        let mac = await keyedDevice("Mac")
        let phone = await keyedDevice("Phone")
        await mac.local.put(".note62/locked.json", "{\"version\":1}")
        await mac.local.put(keyPath, "{\"pair\":1}")
        await mac.local.put(".note62/locked-folders/0123456789abcdef.json", "{\"version\":1,\"path\":\"Private\"}")
        try await mac.sync()
        let uploadedKey = await server.data(keyPath)
        let uploadedIndex = await server.data(".note62/locked.json")
        #expect(uploadedKey != nil && uploadedIndex != nil)
        try await phone.sync()
        #expect(await phone.local.text(keyPath) == "{\"pair\":1}")
        #expect(await phone.local.text(".note62/locked-folders/0123456789abcdef.json") != nil)

        // The mark of a folder is removed on the phone: it goes from the Mac without the trash and the history.
        await phone.local.remove(".note62/locked-folders/0123456789abcdef.json")
        try await phone.sync()
        #expect(await server.data(".note62/locked-folders/0123456789abcdef.json") == nil)
        let removal = try await mac.sync()
        #expect(removal.deletedLocal == [".note62/locked-folders/0123456789abcdef.json"])
        #expect(await mac.local.data(".note62/locked-folders/0123456789abcdef.json") == nil)
        #expect(await mac.local.trashed.isEmpty)
        #expect(await mac.history.records.isEmpty)
    }

    @Test func aKeyFileIsNeverDeletedByASynchronization() async throws {
        let mac = await keyedDevice("Mac")
        let phone = await keyedDevice("Phone")
        await mac.local.put(keyPath, "{\"pair\":1}")
        try await mac.sync()
        try await phone.sync()

        // Gone from the server (another client): the device keeps it and puts it back.
        await server.remove(keyPath)
        try await mac.sync()
        #expect(await mac.local.text(keyPath) == "{\"pair\":1}")
        try await mac.sync()
        #expect(await server.text(keyPath) == "{\"pair\":1}")

        // Gone from this device (a folder removed by hand): it comes back from the server.
        await phone.local.remove(keyPath)
        try await phone.sync()
        #expect(await phone.local.text(keyPath) == "{\"pair\":1}")
        #expect(await server.text(keyPath) == "{\"pair\":1}")
        #expect(await phone.local.trashed.isEmpty)
    }

    @Test func aKeyFileChangedOnTwoDevicesTakesTheServerVersionWithoutACopy() async throws {
        let mac = await keyedDevice("Mac")
        let phone = await keyedDevice("Phone")
        await mac.local.put(keyPath, "{\"password\":\"old\"}")
        try await mac.sync()
        try await phone.sync()
        await mac.local.put(keyPath, "{\"password\":\"mac\"}")
        await phone.local.put(keyPath, "{\"password\":\"phone\"}")
        try await mac.sync()

        let report = try await phone.sync()
        #expect(report.conflicts.isEmpty)
        #expect(await phone.local.text(keyPath) == "{\"password\":\"mac\"}")
        #expect(await phone.local.paths().filter { $0.hasPrefix(".note62/lock-keys/") } == [keyPath])
        #expect(await server.paths().filter { $0.hasPrefix(".note62/lock-keys/") } == [keyPath])
        #expect(await phone.history.records.isEmpty)
        #expect(await phone.storage.state?.conflicts.isEmpty == true)

        // The phone lost its change and says so until the user was told, also after another run; the Mac lost nothing.
        #expect(await phone.storage.state?.lockKeyReplaced == true)
        try await phone.sync()
        #expect(await phone.engine.lockKeyWasReplaced)
        #expect(await mac.engine.lockKeyWasReplaced == false)
        try await phone.engine.forgetReplacedLockKey()
        try await phone.sync()
        #expect(await phone.storage.state?.lockKeyReplaced == false)
    }

    @Test func aKeyFileThatOnlyCameFromTheServerIsNoLostChange() async throws {
        let mac = await keyedDevice("Mac")
        let phone = await keyedDevice("Phone")
        await mac.local.put(keyPath, "{\"password\":\"old\"}")
        try await mac.sync()
        try await phone.sync()
        await mac.local.put(keyPath, "{\"password\":\"mac\"}")
        try await mac.sync()
        try await phone.sync()
        #expect(await phone.local.text(keyPath) == "{\"password\":\"mac\"}")
        #expect(await phone.engine.lockKeyWasReplaced == false)
    }

    /// The password is being changed while a run brings the file of another device: the run waits for the change and
    /// then does not write over it.
    @Test func aDownloadedKeyFileWaitsForAChangeOfThePassword() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("keys-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent(keyPath)
        try FileManager.default.createDirectory(
            at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("old".utf8).write(to: file)
        let store = VaultLocalStore(vault: try Vault.open(at: root), syncsLockJournal: true)
        let path = keyPath
        let holdsLock = DispatchSemaphore(value: 0)
        let changed = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            try? LockKeyStorage(vaultRoot: root).withLock {
                holdsLock.signal()
                Thread.sleep(forTimeInterval: 0.3)
                try Data("changed here".utf8).write(to: file)
            }
            changed.signal()
        }
        let written = try await Task.detached {
            Self.wait(holdsLock)
            return try await store.write(
                Data("from the server".utf8), to: path, expectedHash: ContentHash.sha256Hex(Data("old".utf8)))
        }.value
        await Task.detached { Self.wait(changed) }.value
        #expect(!written)
        #expect(try Data(contentsOf: file) == Data("changed here".utf8))
    }

    private static func wait(_ semaphore: DispatchSemaphore) { semaphore.wait() }

    @Test func aDeviceWithoutLockSupportLeavesTheLockStateAlone() async throws {
        let plain = TestDevice("Plain", server: server, clock: clock)
        await plain.local.put(keyPath, "{\"pair\":1}")
        await plain.local.put(".note62/locked.json", "{}")
        await plain.local.put("a.md", "note\n")
        await server.put(".note62/lock-keys/other.json", "{}")
        try await plain.sync()
        let uploadedKey = await server.data(keyPath)
        let uploadedIndex = await server.data(".note62/locked.json")
        #expect(uploadedKey == nil && uploadedIndex == nil)
        #expect(await plain.local.data(".note62/lock-keys/other.json") == nil)
        #expect(await server.text("a.md") == "note\n")
    }

    // MARK: The retry queue of the journal (#260)

    @Test func aRecordThatCannotBeDownloadedDoesNotHoldTheChangeToken() async throws {
        let hooks = AdapterHooks()
        let refusal = RefusalSwitch()
        let capabilities: SyncCapabilities = [.conditionalWrite, .changeToken]
        let refusing = PathReadRefusingAdapter(
            base: InMemorySyncAdapter(server: server, capabilities: capabilities, hooks: hooks), refusal: refusal
        ) { $0.hasPrefix(".note62/lock-journal/") && !$0.contains("/acks/") }
        let mac = TestDevice("Mac", clock: clock, adapter: refusing, hooks: hooks, lock: support("mac"))
        await mac.local.put("a.md", "one\n")
        try await mac.sync()
        try await mac.sync()
        let before = await mac.storage.state?.remoteToken
        #expect(before != nil)
        let entry = try record("x.md", "x.md.n62lock", by: "phone")
        await server.put(entry.path, entry.data)
        await server.put("b.md", "other\n")

        let first = try await mac.sync()
        #expect(first.failed.isEmpty && first.lockJournalFailures.map(\.path) == [entry.path])
        #expect(await mac.local.text("b.md") == "other\n")
        #expect(await mac.storage.state?.remoteToken != before, "the cursor moves on")
        #expect(await mac.storage.state?.lockRetry == [entry.path])

        // The record is not listed again, and a run asks for it by its path: still refused, still queued.
        let second = try await mac.sync()
        #expect(second.lockJournalFailures.map(\.path) == [entry.path])
        #expect(await mac.storage.state?.lockRetry == [entry.path])

        refusal.refuses = false
        let third = try await mac.sync()
        #expect(third.lockJournalFailures.isEmpty)
        #expect(await mac.local.data(entry.path) != nil)
        #expect(await mac.storage.state?.lockRetry == [])
    }

    @Test func aQueuedRecordWhoseStatFailsStaysQueued() async throws {
        let hooks = AdapterHooks()
        let refusal = RefusalSwitch()
        let capabilities: SyncCapabilities = [.conditionalWrite, .changeToken]
        let refusing = PathReadRefusingAdapter(
            base: InMemorySyncAdapter(server: server, capabilities: capabilities, hooks: hooks), refusal: refusal
        ) { $0.hasPrefix(".note62/lock-journal/") && !$0.contains("/acks/") }
        let mac = TestDevice("Mac", clock: clock, adapter: refusing, hooks: hooks, lock: support("mac"))
        await mac.local.put("a.md", "one\n")
        try await mac.sync()
        try await mac.sync()
        let entry = try record("x.md", "x.md.n62lock", by: "phone")
        await server.put(entry.path, entry.data)
        try await mac.sync()
        #expect(await mac.storage.state?.lockRetry == [entry.path])

        // The next run cannot even ask for the record: it is not forgotten.
        refusal.refusesStat = true
        let second = try await mac.sync()
        #expect(second.lockJournalFailures.map(\.path) == [entry.path])
        #expect(await mac.storage.state?.lockRetry == [entry.path])

        refusal.refusesStat = false
        refusal.refuses = false
        try await mac.sync()
        #expect(await mac.local.data(entry.path) != nil)
        #expect(await mac.storage.state?.lockRetry == [])
    }

    @Test func aQueuedRecordThatIsGoneFromTheServerLeavesTheQueue() async throws {
        let hooks = AdapterHooks()
        let refusal = RefusalSwitch()
        let capabilities: SyncCapabilities = [.conditionalWrite, .changeToken]
        let refusing = PathReadRefusingAdapter(
            base: InMemorySyncAdapter(server: server, capabilities: capabilities, hooks: hooks), refusal: refusal
        ) { $0.hasPrefix(".note62/lock-journal/") && !$0.contains("/acks/") }
        let mac = TestDevice("Mac", clock: clock, adapter: refusing, hooks: hooks, lock: support("mac"))
        await mac.local.put("a.md", "one\n")
        try await mac.sync()
        try await mac.sync()
        let entry = try record("x.md", "x.md.n62lock", by: "phone")
        await server.put(entry.path, entry.data)
        try await mac.sync()
        #expect(await mac.storage.state?.lockRetry == [entry.path])

        await server.remove(entry.path)  // pruned by another device
        refusal.refuses = false
        try await mac.sync()
        #expect(await mac.storage.state?.lockRetry == [])
        #expect(await mac.local.data(entry.path) == nil)
    }

    @Test func anUpdateOfAnAlreadySyncedLockStateFileThatCannotBeDownloadedIsRetried() async throws {
        let hooks = AdapterHooks()
        let refusal = RefusalSwitch()
        let capabilities: SyncCapabilities = [.conditionalWrite, .changeToken]
        let refusing = PathReadRefusingAdapter(
            base: InMemorySyncAdapter(server: server, capabilities: capabilities, hooks: hooks), refusal: refusal
        ) { $0 == ".note62/locked.json" }
        let mac = TestDevice("Mac", clock: clock, adapter: refusing, hooks: hooks, lock: support("mac"))
        refusal.refuses = false
        await server.put(".note62/locked.json", "{\"version\":1}")
        await mac.local.put("a.md", "one\n")
        try await mac.sync()
        try await mac.sync()
        #expect(await mac.local.text(".note62/locked.json") == "{\"version\":1}")

        // Another device updates the index; this device cannot download it, and the cursor moves on.
        refusal.refuses = true
        await server.put(".note62/locked.json", "{\"version\":2}")
        let first = try await mac.sync()
        #expect(first.lockJournalFailures.map(\.path) == [".note62/locked.json"])
        #expect(await mac.storage.state?.lockRetry == [".note62/locked.json"])
        #expect(await mac.local.text(".note62/locked.json") == "{\"version\":1}")

        // Nothing is listed again, but the queued path is asked for.
        let second = try await mac.sync()
        #expect(second.lockJournalFailures.map(\.path) == [".note62/locked.json"])

        refusal.refuses = false
        try await mac.sync()
        #expect(await mac.local.text(".note62/locked.json") == "{\"version\":2}")
        #expect(await mac.storage.state?.lockRetry == [])
        #expect(await server.text(".note62/locked.json") == "{\"version\":2}")
    }

    @Test func aRemoteDeletionOfALockStateFileThatCannotBeAppliedIsRetried() async throws {
        let hooks = AdapterHooks()
        let capabilities: SyncCapabilities = [.conditionalWrite, .changeToken]
        let adapter = InMemorySyncAdapter(server: server, capabilities: capabilities, hooks: hooks)
        let mac = TestDevice("Mac", clock: clock, adapter: adapter, hooks: hooks, lock: support("mac"))
        await server.put(".note62/locked.json", "{\"version\":1}")
        await mac.local.put("a.md", "one\n")
        try await mac.sync()
        try await mac.sync()
        #expect(await mac.local.text(".note62/locked.json") == "{\"version\":1}")

        // Another device removes the index; this device cannot erase its copy, and the cursor moves on.
        await mac.local.setRefusesErase(true)
        await server.remove(".note62/locked.json")
        let first = try await mac.sync()
        #expect(first.lockJournalFailures.map(\.path) == [".note62/locked.json"])
        #expect(await mac.storage.state?.lockRetry == [".note62/locked.json"])

        // The incremental listing does not name the deletion again, but the queued path is decided again.
        let second = try await mac.sync()
        #expect(second.lockJournalFailures.map(\.path) == [".note62/locked.json"])
        #expect(await mac.local.text(".note62/locked.json") == "{\"version\":1}")

        await mac.local.setRefusesErase(false)
        try await mac.sync()
        #expect(await mac.local.text(".note62/locked.json") == nil)
        #expect(await mac.storage.state?.lockRetry == [])
        #expect(await server.text(".note62/locked.json") == nil)
    }

    @Test func aDeletionSeenOnlyInACompleteListingThatCannotBeAppliedIsRetried() async throws {
        let hooks = AdapterHooks()
        let capabilities: SyncCapabilities = [.conditionalWrite, .changeToken]
        let adapter = InMemorySyncAdapter(server: server, capabilities: capabilities, hooks: hooks)
        let mac = TestDevice("Mac", clock: clock, adapter: adapter, hooks: hooks, lock: support("mac"))
        await server.put(".note62/locked.json", "{\"version\":1}")
        await mac.local.put("a.md", "one\n")
        try await mac.sync()
        try await mac.sync()

        // The server restarts and lists everything (no deletions named); this device cannot erase its copy.
        await mac.local.setRefusesErase(true)
        await server.remove(".note62/locked.json")
        await server.setListsCompletely(true)
        let first = try await mac.sync()
        #expect(first.lockJournalFailures.map(\.path) == [".note62/locked.json"])
        #expect(await mac.storage.state?.lockRetry == [".note62/locked.json"])

        // Incremental listings again: the queued deletion is decided again and applied once erasing works.
        await server.setListsCompletely(false)
        await mac.local.setRefusesErase(false)
        try await mac.sync()
        #expect(await mac.local.text(".note62/locked.json") == nil)
        #expect(await mac.storage.state?.lockRetry == [])
    }

    @Test func theRetryQueueSurvivesARestartAndAnOldStateHasNone() throws {
        var state = SyncState()
        state.lockRetry = [".note62/lock-journal/a.json"]
        let data = try JSONEncoder().encode(state)
        #expect(try JSONDecoder().decode(SyncState.self, from: data).lockRetry == state.lockRetry)
        var object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        object["lockRetry"] = nil
        let old = try JSONSerialization.data(withJSONObject: object)
        #expect(try JSONDecoder().decode(SyncState.self, from: old).lockRetry.isEmpty)
    }
}

/// Which key files this device has, as the sync support asks for them.
final class KeyShelf: @unchecked Sendable {
    private let lock = NSLock()
    private var kids: Set<String> = []

    func has(_ kid: String) -> Bool { lock.withLock { kids.contains(kid) } }

    func set(_ kid: String, _ present: Bool) {
        lock.withLock { if present { kids.insert(kid) } else { kids.remove(kid) } }
    }
}

final class ReadLog: @unchecked Sendable {
    private let lock = NSLock()
    private var log: [String] = []
    var paths: [String] { lock.withLock { log } }
    func add(_ path: String) { lock.withLock { log.append(path) } }
}

/// A server that refuses to hand out the files that `matches` selects (a per-file error, not one of the run).
struct PathReadRefusingAdapter: SyncAdapter {
    let base: InMemorySyncAdapter
    let refusal: RefusalSwitch
    let matches: @Sendable (String) -> Bool
    var identifier: String { base.identifier }
    var capabilities: SyncCapabilities { base.capabilities }

    func list(since token: String?) async throws -> RemoteListing { try await base.list(since: token) }
    func stat(_ path: String) async throws -> RemoteFileInfo? {
        if refusal.refusesStat && matches(path) { throw SyncAdapterError.rejected(path) }
        return try await base.stat(path)
    }
    func read(_ path: String) async throws -> RemoteFile {
        if refusal.refuses && matches(path) { throw SyncAdapterError.rejected(path) }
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
