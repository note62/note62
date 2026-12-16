import Foundation
@_spi(Testing) import LockKit
import Testing
import VaultKit

@testable import SyncKit

/// What a device keeps of a note after the note was locked (`docs/16-zamcene-poznamky.md`, "Starší nešifrované verze
/// při zamknutí"): the versions in the local history are sealed under the name of the locked file, and the readable
/// copies in the vault trash are removed. Only the public key is needed for that.
@Suite struct LockHistorySealTests {
    let server = InMemoryRemoteServer()
    let clock = TestClock()

    /// A real key pair, so that the password opens what the other device sealed.
    final class RealKey: @unchecked Sendable {
        let file: LockKeyFile
        let unlocked: UnlockedKey
        let lock = NSLock()
        private var held = true

        init() throws {
            let created = try LockKeyFile.create(
                password: "pw", suite: .classical, withRecovery: false,
                kdf: KDFParameters(iterations: 1, salt: Data(repeating: 9, count: 16)), policy: .testing,
                random: SystemLockRandom())
            file = created.file
            unlocked = created.unlocked
        }

        var kid: String { file.kid }
        var isHeld: Bool { lock.withLock { held } }
        func setHeld(_ value: Bool) { lock.withLock { held = value } }

        func encrypt(_ data: Data) -> Data? { try? LockedFile.encrypt(data, to: unlocked.publicKey) }

        /// What a person gets after typing the password.
        func open(_ data: Data) throws -> String {
            let key = try file.unlock(password: "pw", policy: .testing)
            return try #require(String(bytes: try LockedFile.decrypt(data, with: key), encoding: .utf8))
        }
    }

    let key: RealKey

    init() throws { key = try RealKey() }

    func device(_ name: String, encrypting: Bool = true) -> TestDevice {
        let key = key
        let support = SyncLockSupport(
            deviceID: name.lowercased(), encrypt: { encrypting ? key.encrypt($0) : nil },
            hasKey: { $0 == key.kid && key.isHeld })
        return TestDevice(name, server: server, clock: clock, lock: support)
    }

    func encodedRecord(_ path: String, by writer: String) throws -> (path: String, data: Data) {
        let record = try LockJournalRecord.transition(
            .lock, items: [.init(from: path, to: path + ".n62lock", mode: .inPlace)], device: writer,
            time: Date(timeIntervalSince1970: 1_800_000_000))
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return (record.relativePath, try encoder.encode(record))
    }

    /// What the locking device does: the record first, then the encrypted file replaces the readable one.
    func lock(_ device: TestDevice, _ path: String, plain: String, as writer: String) async throws {
        let record = try encodedRecord(path, by: writer)
        await device.local.put(record.path, record.data)
        clock.advance(by: 10)
        await device.local.put(path + ".n62lock", try #require(key.encrypt(Data(plain.utf8))))
        await device.local.remove(path)
    }

    /// Two versions of `Secret.md` and one of another note in the history of `device`, and a readable copy of
    /// `Secret.md` and of another note in its trash.
    func fill(_ device: TestDevice, plain: String) async throws {
        try await device.versions.preserve(path: "Secret.md", data: Data("old text\n".utf8), reason: .replacedByRemote)
        try await device.versions.preserve(path: "Secret.md", data: Data(plain.utf8), reason: .saved)
        try await device.versions.preserve(path: "Other.md", data: Data("other\n".utf8), reason: .saved)
        await device.local.put("Other.md", "other\n")
        try await device.local.trash("Other.md")
        await device.local.put("Secret.md", "trashed copy\n")
        try await device.local.trash("Secret.md")
    }

    @Test func aLockOnOneDeviceSealsTheHistoryAndEmptiesTheTrashOfTheOtherAndThePasswordOpensIt() async throws {
        let phone = device("Phone")
        let mac = device("Mac")
        let plain = "readable text\n"
        await phone.local.put("Secret.md", plain)
        try await phone.sync()
        try await mac.sync()
        try await fill(mac, plain: plain)
        await mac.local.put("Secret.md", plain)  // the same content again: nothing changed here

        try await lock(phone, "Secret.md", plain: plain, as: "phone")
        try await phone.sync()
        let report = try await mac.sync()

        #expect(report.lockErased == ["Secret.md"] && report.lockJournalFailures.isEmpty)
        #expect(await mac.local.data("Secret.md") == nil)
        // The trash holds no readable copy of the note (the other note stays).
        let trashed = await mac.local.trashed.map(\.path)
        #expect(trashed == ["Other.md"])
        // The history has no version of the readable path; the sealed ones are under the locked name.
        #expect(try await mac.versions.versions(of: "Secret.md").isEmpty)
        let sealed = try await mac.versions.versions(of: "Secret.md.n62lock")
        #expect(sealed.count == 2)
        var texts: Set<String> = []
        for version in sealed {
            let data = try await mac.versions.data(for: version)
            #expect(LockedFile.looksLocked(data))
            #expect(data.range(of: Data("text".utf8)) == nil)
            texts.insert(try key.open(data))
        }
        #expect(texts == ["old text\n", plain])
        #expect(try await mac.versions.versions(of: "Other.md").count == 1)
        // The password opens the note itself, too.
        let twin = try #require(await mac.local.data("Secret.md.n62lock"))
        #expect(try key.open(twin) == plain)
        // The recording history of the test (a plain copy of everything the engine preserved) holds none either.
        #expect(await mac.history.records.allSatisfy { $0.path != "Secret.md" || LockedFile.looksLocked($0.data) })
        // Nothing readable reached the server.
        for path in await server.paths() { #expect(await server.text(path)?.contains("text") != true, "\(path)") }
    }

    @Test func theLocalHistoryOfTheDeviceThatLockedIsSealedToo() async throws {
        let phone = device("Phone")
        await phone.local.put("Secret.md", "readable text\n")
        try await phone.sync()
        try await phone.versions.preserve(path: "Secret.md", data: Data("readable text\n".utf8), reason: .saved)

        try await lock(phone, "Secret.md", plain: "readable text\n", as: "phone")
        try await phone.sync()

        #expect(try await phone.versions.versions(of: "Secret.md").isEmpty)
        let sealed = try await phone.versions.versions(of: "Secret.md.n62lock")
        #expect(sealed.count == 1)
        #expect(try key.open(try await phone.versions.data(for: try #require(sealed.first))) == "readable text\n")
    }

    @Test func withoutTheKeyTheHistoryWaitsAndIsSealedWhenTheKeyArrives() async throws {
        let phone = device("Phone")
        let mac = device("Mac")
        await phone.local.put("Secret.md", "readable text\n")
        try await phone.sync()
        try await mac.sync()
        try await fill(mac, plain: "readable text\n")
        await mac.local.put("Secret.md", "readable text\n")
        key.setHeld(false)
        try await lock(phone, "Secret.md", plain: "readable text\n", as: "phone")
        try await phone.sync()

        let held = try await mac.sync()
        #expect(held.lockDeferred == ["Secret.md"] && held.lockErased.isEmpty)
        #expect(await mac.local.text("Secret.md") == "readable text\n")
        #expect(await mac.local.trashed.contains { $0.path == "Secret.md" })
        #expect(try await mac.versions.versions(of: "Secret.md.n62lock").isEmpty)

        key.setHeld(true)
        let later = try await mac.sync()
        #expect(later.lockErased == ["Secret.md"] && later.lockDeferred.isEmpty)
        #expect(try await mac.versions.versions(of: "Secret.md").isEmpty)
        #expect(try await mac.versions.versions(of: "Secret.md.n62lock").count == 2)
        #expect(await mac.local.trashed.allSatisfy { $0.path != "Secret.md" })
    }

    @Test func aVersionThatCannotBeEncryptedKeepsTheNoteAndTheRecordForTheNextRun() async throws {
        let phone = device("Phone")
        let mac = device("Mac", encrypting: false)
        await phone.local.put("Secret.md", "readable text\n")
        try await phone.sync()
        try await mac.sync()
        try await fill(mac, plain: "readable text\n")
        await mac.local.put("Secret.md", "readable text\n")
        try await lock(phone, "Secret.md", plain: "readable text\n", as: "phone")
        try await phone.sync()

        let report = try await mac.sync()
        #expect(report.lockErased.isEmpty)
        #expect(report.lockDeferred == ["Secret.md"])
        #expect(report.lockJournalFailures.contains { $0.path == "Secret.md" })
        #expect(await mac.local.text("Secret.md") == "readable text\n")
        // Nothing was changed halfway: the versions are all still there.
        #expect(try await mac.versions.versions(of: "Secret.md").count == 2)
        #expect(try await mac.versions.versions(of: "Secret.md.n62lock").isEmpty)
    }

    @Test func aNoteThatIsNotHereAnymoreIsSealedInTheHistoryAndTheTrash() async throws {
        let phone = device("Phone")
        let mac = device("Mac")
        await phone.local.put("Secret.md", "readable text\n")
        try await phone.sync()
        try await mac.sync()
        // The note was removed here earlier (by the user), leaving versions and a trashed copy.
        try await fill(mac, plain: "readable text\n")
        await mac.local.remove("Secret.md")
        try await lock(phone, "Secret.md", plain: "readable text\n", as: "phone")
        try await phone.sync()

        let report = try await mac.sync()
        #expect(report.lockJournalFailures.isEmpty)
        #expect(try await mac.versions.versions(of: "Secret.md").isEmpty)
        #expect(try await mac.versions.versions(of: "Secret.md.n62lock").count == 2)
        #expect(await mac.local.trashed.allSatisfy { $0.path != "Secret.md" })
    }

    @Test func aRecordWhoseEncryptedFileIsNotAContainerSealsNothing() async throws {
        let mac = device("Mac")
        await mac.local.put("Secret.md", "readable text\n")
        try await mac.sync()
        try await mac.versions.preserve(path: "Secret.md", data: Data("readable text\n".utf8), reason: .saved)
        await mac.local.remove("Secret.md")
        let record = try encodedRecord("Secret.md", by: "phone")
        await server.put(record.path, record.data)
        await server.put("Secret.md.n62lock", "not a container")
        await server.remove("Secret.md")

        try await mac.sync()
        #expect(try await mac.versions.versions(of: "Secret.md").count == 1)
    }

    // MARK: The history itself

    @Test func sealingReplacesTheContentAndDeletesTheReadableBlobs() async throws {
        let storage = InMemoryVersionHistoryStorage()
        let history = StoredVersionHistory(storage: storage, deviceName: "Mac")
        try await history.preserve(path: "a.md", data: Data("one".utf8), reason: .saved)
        try await history.preserve(path: "a.md", data: Data("two".utf8), reason: .replacedByRemote)
        // The same content, another note.
        try await history.preserve(path: "b.md", data: Data("one".utf8), reason: .saved)

        let count = try await history.sealVersions(of: "a.md", as: "a.md.n62lock") { Data("E:".utf8) + $0 }
        #expect(count == 2)
        #expect(try await history.versions(of: "a.md").isEmpty)
        let sealed = try await history.versions(of: "a.md.n62lock")
        #expect(sealed.count == 2)
        var contents: Set<Data> = []
        for version in sealed { contents.insert(try await history.data(for: version)) }
        #expect(contents == [Data("E:one".utf8), Data("E:two".utf8)])
        // `two` is gone as readable content; `one` stays readable only for the note that is not locked.
        let readable = try await history.versions(of: "b.md")
        #expect(try await history.data(for: try #require(readable.first)) == Data("one".utf8))
        #expect(await storage.blobHashes().count == 3)
        #expect(await history.hasVersions(of: "a.md.n62lock"))
        #expect(await history.hasVersions(of: "a.md") == false)
    }

    @Test func aFailedSealingChangesNothing() async throws {
        let storage = InMemoryVersionHistoryStorage()
        let history = StoredVersionHistory(storage: storage, deviceName: "Mac")
        try await history.preserve(path: "a.md", data: Data("one".utf8), reason: .saved)
        try await history.preserve(path: "a.md", data: Data("two".utf8), reason: .replacedByRemote)
        let before = await storage.blobHashes()

        await #expect(throws: HistoryError.self) {
            try await history.sealVersions(of: "a.md", as: "a.md.n62lock") { $0 == Data("two".utf8) ? nil : $0 }
        }
        #expect(try await history.versions(of: "a.md").count == 2)
        #expect(await storage.blobHashes() == before)
    }

    @Test func theVaultTrashLosesTheReadableCopiesOfTheLockedNoteOnly() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("seal-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: url) }
        let vault = try Vault.open(at: url)
        try vault.writeNote("secret\n", to: "Notes/Secret.md")
        try vault.writeNote("other\n", to: "Notes/Secret 2.md")
        try vault.writeNote("elsewhere\n", to: "Secret.md")
        try vault.moveToTrash("Notes/Secret.md")
        try vault.moveToTrash("Notes/Secret 2.md")
        try vault.moveToTrash("Secret.md")

        let store = VaultLocalStore(vault: vault)
        #expect(try await store.forgetTrashed("Notes/Secret.md") == 1)
        let left = try VaultTrash(vault: vault).items().map(\.originalPath).sorted()
        #expect(left == ["Notes/Secret 2.md", "Secret.md"])
        #expect(try await store.forgetTrashed("Notes/Secret.md") == 0)
    }
}
