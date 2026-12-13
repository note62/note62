import Foundation
import LockKit
import Testing

@testable import SyncKit

/// The engine over the encryption layer and the in-memory server: what the server sees, and what happens when it
/// serves something else than what was written.
@Suite struct EncryptedSyncTests {
    private let secret = "Zlatý poklad pod dubem"

    private func standardChars(_ path: String) -> Bool {
        path.utf8.allSatisfy { byte in
            (byte >= 0x30 && byte <= 0x39) || (byte >= 0x41 && byte <= 0x5A) || (byte >= 0x61 && byte <= 0x7A)
                || byte == 0x2D || byte == 0x5F || byte == 0x2F
        }
    }

    @Test func adapterContractHolds() async throws {
        let server = InMemoryRemoteServer()
        let created = try await createVault(on: server)
        try await runAdapterContract(created.adapter)
    }

    @Test func twoDevicesSyncBothWaysAndTheServerSeesNothingReadable() async throws {
        let server = InMemoryRemoteServer()
        let clock = TestClock()
        let created = try await createVault(on: server)
        let opened = try await openVault(on: server)
        let mac = TestDevice("Mac", clock: clock, encrypted: created.adapter)
        let phone = TestDevice("Phone", clock: clock, encrypted: opened.adapter)

        await mac.edit("Projekty/Tajný plán.md", "# Plán\n\(secret)\n")
        await mac.edit("Deník/2026-12-13.md", "Dnes jsem našel \(secret).\n")
        try await mac.sync()
        let first = try await phone.sync()
        #expect(Set(first.downloaded) == ["Deník/2026-12-13.md", "Projekty/Tajný plán.md"])
        let received = await phone.local.data("Projekty/Tajný plán.md")
        #expect(received == Data("# Plán\n\(secret)\n".utf8))

        await phone.edit("Projekty/Tajný plán.md", "# Plán\n\(secret)\nDruhý řádek z telefonu\n")
        await phone.local.put("Přílohy/obrázek.png", Data([0x89, 0x50, 0x4E, 0x47, 0x00, 0xFF]))
        try await phone.sync()
        let second = try await mac.sync()
        #expect(Set(second.downloaded) == ["Přílohy/obrázek.png", "Projekty/Tajný plán.md"])
        let edited = await mac.local.data("Projekty/Tajný plán.md")
        #expect(edited == Data("# Plán\n\(secret)\nDruhý řádek z telefonu\n".utf8))

        // Rename and delete cross the server too.
        let moved = await phone.local.data("Deník/2026-12-13.md")
        let movedData = try #require(moved)
        await phone.local.put("Archiv/2026-12-13.md", movedData)
        await phone.local.remove("Deník/2026-12-13.md")
        try await phone.sync()
        let third = try await mac.sync()
        #expect(third.moved.map(\.to) == ["Archiv/2026-12-13.md"] || third.downloaded.contains("Archiv/2026-12-13.md"))
        let gone = await mac.local.data("Deník/2026-12-13.md")
        #expect(gone == nil)
        await mac.local.remove("Přílohy/obrázek.png")
        try await mac.sync()
        try await phone.sync()
        let removed = await phone.local.data("Přílohy/obrázek.png")
        #expect(removed == nil)

        // The server: no readable name, no readable content, nothing but the header and opaque files.
        let snapshot = await server.snapshot
        #expect(snapshot[VaultHeader.fileName] != nil)
        let files = await storedFiles(server)
        #expect(files.count == 2)
        let secretBytes = Data(secret.utf8)
        for (path, data) in snapshot {
            if path != VaultHeader.fileName { #expect(standardChars(path), "name \(path)") }
            #expect(data.range(of: secretBytes) == nil)
            #expect(data.range(of: Data("plán".utf8)) == nil)
            #expect(data.range(of: Data("Plán".utf8)) == nil)
        }
        for path in snapshot.keys {
            for word in ["Tajný", "Projekty", "Deník", "Archiv", "obrázek", ".md", ".png"] {
                #expect(!path.contains(word))
            }
        }
        let header = try #require(await server.text(VaultHeader.fileName))
        #expect(!header.contains(testPassword))
        #expect(!header.contains(created.key.exportedBytes().base64EncodedString()))
        #expect(created.adapter.listingIssues().isEmpty)
    }

    @Test func fileOfAnotherClientOnTheServerIsLeftAlone() async throws {
        let server = InMemoryRemoteServer()
        let clock = TestClock()
        let created = try await createVault(on: server)
        let mac = TestDevice("Mac", clock: clock, encrypted: created.adapter)
        await server.put("README.txt", "readable, not ours")
        await mac.edit("a.md", "alpha")
        let report = try await mac.sync()
        #expect(report.failed.isEmpty)
        let text = await server.text("README.txt")
        #expect(text == "readable, not ours")
        let local = await mac.local.data("README.txt")
        #expect(local == nil)
        #expect(created.adapter.listingIssues() == ["README.txt"])
        #expect(await created.adapter.listingProblems() == [ListingIssue(kind: .foreignName, name: "README.txt")])
    }

    // MARK: A server that serves something else

    private struct Fixture {
        let server: InMemoryRemoteServer
        let mac: TestDevice
        let phone: TestDevice
        let key: VaultKey
    }

    private func twoDevicesWithOneFile() async throws -> Fixture {
        let server = InMemoryRemoteServer()
        let clock = TestClock()
        let created = try await createVault(on: server)
        let opened = try await openVault(on: server)
        let mac = TestDevice("Mac", clock: clock, encrypted: created.adapter)
        let phone = TestDevice("Phone", clock: clock, encrypted: opened.adapter)
        await mac.edit("a.md", "# A\n\(secret)\n")
        await mac.edit("b.md", "# B\nbeta\n")
        try await mac.sync()
        try await phone.sync()
        return Fixture(server: server, mac: mac, phone: phone, key: created.key)
    }

    private func expectRefused(
        _ tamper: (_ path: String, _ data: Data) -> Data, file: String = "a.md"
    ) async throws {
        let fixture = try await twoDevicesWithOneFile()
        let (server, mac, phone, key) = (fixture.server, fixture.mac, fixture.phone, fixture.key)
        let stored = try VaultCrypto.encryptPath(file, key: key)
        // Another device uploads a newer version, then the server damages it.
        await mac.edit(file, "# changed\nnew text\n")
        try await mac.sync()
        let newest = try #require(await server.data(stored))
        await server.put(stored, tamper(stored, newest))
        let before = await phone.local.files.mapValues(\.data)
        let report = try await phone.sync()
        #expect(report.failed.map(\.path) == [file])
        let after = await phone.local.files.mapValues(\.data)
        #expect(after == before)
        #expect(report.downloaded.isEmpty)
        // The damage is not carried back to the other device either.
        let next = try await mac.sync()
        #expect(next.downloaded.isEmpty)
    }

    @Test func modifiedFileIsRefused() async throws {
        try await expectRefused { _, data in
            var changed = data
            changed[changed.count / 2] ^= 0x80
            return changed
        }
    }

    @Test func truncatedFileIsRefused() async throws {
        try await expectRefused { _, data in data.prefix(data.count - 5) }
    }

    @Test func fileTruncatedToNothingIsRefused() async throws {
        try await expectRefused { _, _ in Data() }
    }

    @Test func plainContentInPlaceOfAFileIsRefused() async throws {
        try await expectRefused { _, _ in Data("# changed on the server\n".utf8) }
    }

    @Test func fileSwappedWithAnotherPathIsRefused() async throws {
        let fixture = try await twoDevicesWithOneFile()
        let (server, mac, phone, key) = (fixture.server, fixture.mac, fixture.phone, fixture.key)
        let pathA = try VaultCrypto.encryptPath("a.md", key: key)
        let pathB = try VaultCrypto.encryptPath("b.md", key: key)
        let dataB = try #require(await server.data(pathB))
        await mac.edit("a.md", "# A edited\n")
        try await mac.sync()
        await server.put(pathA, dataB)  // valid ciphertext, but of another path
        let before = await phone.local.files.mapValues(\.data)
        let report = try await phone.sync()
        #expect(report.failed.map(\.path) == ["a.md"])
        let after = await phone.local.files.mapValues(\.data)
        #expect(after == before)
    }

    @Test func fileMovedToAnotherFolderOnTheServerIsHidden() async throws {
        let fixture = try await twoDevicesWithOneFile()
        let (server, phone, key) = (fixture.server, fixture.phone, fixture.key)
        // A folder renamed by the server: the token of the file was made for another parent.
        let fileToken = try VaultCrypto.encryptComponent("b.md", parent: "", key: key)
        let folderToken = try VaultCrypto.encryptComponent("Folder", parent: "", key: key)
        let data = try #require(await server.data(fileToken))
        await server.put("\(folderToken)/\(fileToken)", data)
        let report = try await phone.sync()
        #expect(report.failed.isEmpty)
        let local = await phone.local.files.keys.sorted()
        #expect(local == ["a.md", "b.md"])
    }

    @Test func headerReplacedByAnotherVaultStopsTheRun() async throws {
        let fixture = try await twoDevicesWithOneFile()
        let (server, phone) = (fixture.server, fixture.phone)
        let stranger = InMemoryRemoteServer()
        _ = try await createVault(on: stranger)
        let foreign = try #require(await stranger.data(VaultHeader.fileName))
        await server.put(VaultHeader.fileName, foreign)
        let before = await phone.local.files.mapValues(\.data)
        await #expect(throws: VaultEncryptionError.vaultChanged) { try await phone.sync() }
        let after = await phone.local.files.mapValues(\.data)
        #expect(after == before)
    }

    @Test func missingHeaderStopsTheRunAndDeletesNothing() async throws {
        let fixture = try await twoDevicesWithOneFile()
        let (server, phone) = (fixture.server, fixture.phone)
        await server.remove(VaultHeader.fileName)
        let before = await phone.local.files.mapValues(\.data)
        await #expect(throws: VaultEncryptionError.headerMissing) { try await phone.sync() }
        let after = await phone.local.files.mapValues(\.data)
        #expect(after == before)
    }

    // MARK: Encrypted against plain

    @Test func clientWithoutEncryptionRefusesAnEncryptedStore() async throws {
        let server = InMemoryRemoteServer()
        let clock = TestClock()
        let created = try await createVault(on: server)
        let mac = TestDevice("Mac", clock: clock, encrypted: created.adapter)
        await mac.edit("a.md", "alpha \(secret)")
        try await mac.sync()

        let plain = TestDevice(
            "Plain", clock: clock, adapter: PlaintextGuardAdapter(InMemorySyncAdapter(server: server)),
            hooks: AdapterHooks())
        await plain.edit("mine.md", "readable and mine")
        let storedBefore = await server.snapshot
        await #expect(throws: VaultEncryptionError.remoteIsEncrypted) { try await plain.sync() }
        let storedAfter = await server.snapshot
        #expect(storedAfter == storedBefore)
        let local = await plain.local.files.mapValues(\.data)
        #expect(local == ["mine.md": Data("readable and mine".utf8)])
    }

    @Test func encryptedClientRefusesAPlainStoreAndWritesNothing() async throws {
        let server = InMemoryRemoteServer()
        await server.put("note.md", "readable")
        let before = await server.snapshot
        let adapter = InMemorySyncAdapter(server: server)
        await #expect(throws: VaultEncryptionError.remoteNotEncrypted) {
            try await VaultEncryption.unlock(adapter, password: testPassword, configuration: fastEncryption)
        }
        await #expect(throws: VaultEncryptionError.remoteNotEmpty) {
            try await VaultEncryption.create(on: adapter, password: testPassword, configuration: fastEncryption)
        }
        let after = await server.snapshot
        #expect(after == before)
    }

    @Test func plainStoreIsTold() async throws {
        let server = InMemoryRemoteServer()
        let adapter = InMemorySyncAdapter(server: server)
        let empty = try await VaultEncryption.inspect(adapter)
        #expect(empty == .plain(isEmpty: true))
        await server.put("note.md", "x")
        let filled = try await VaultEncryption.inspect(adapter)
        #expect(filled == .plain(isEmpty: false))
    }

    @Test func vaultsOfOneStoreAreOneRemoteOnlyWhileTheVaultIsTheSame() async throws {
        let server = InMemoryRemoteServer()
        let first = try await createVault(on: server)
        let second = try await openVault(on: server)
        #expect(first.adapter.identifier == second.adapter.identifier)
        let plain = InMemorySyncAdapter(server: server)
        #expect(first.adapter.identifier != plain.identifier)
        let other = try await createVault(on: InMemoryRemoteServer())
        #expect(other.adapter.identifier != first.adapter.identifier)
    }

    @Test func tooLongNameFailsOnlyItsOwnPath() async throws {
        let server = InMemoryRemoteServer()
        let clock = TestClock()
        let created = try await createVault(on: server)
        let mac = TestDevice("Mac", clock: clock, encrypted: created.adapter)
        let long = String(repeating: "a", count: SyncEncryptionLimits.maximumNameBytes + 1) + ".md"
        await mac.edit(long, "too long")
        await mac.edit("fine.md", "fine")
        let report = try await mac.sync()
        #expect(report.failed.map(\.path) == [long])
        #expect(report.uploaded == ["fine.md"])
    }

    // MARK: Errors of one path are errors of one path

    @Test func renameToATooLongNameFailsOnlyThatPathAndLaterRunsGoOn() async throws {
        let server = InMemoryRemoteServer()
        let clock = TestClock()
        let created = try await createVault(on: server)
        let mac = TestDevice("Mac", clock: clock, encrypted: created.adapter)
        await mac.edit("short.md", "# Short\nsome text of the note\n")
        await mac.edit("other.md", "# Other\n")
        try await mac.sync()

        let moved = try #require(await mac.local.data("short.md"))
        let long = String(repeating: "x", count: SyncEncryptionLimits.maximumNameBytes + 1) + ".md"
        await mac.local.put(long, moved)
        await mac.local.remove("short.md")
        await mac.edit("other.md", "# Other\nedited\n")
        let first = try await mac.sync()
        #expect(first.failed.map(\.path).contains(long))
        #expect(first.uploaded.contains("other.md"))
        let second = try await mac.sync()  // the same again on the next run: nothing stops the whole run
        #expect(second.failed.map(\.path).contains(long))
        let otherPath = try VaultCrypto.encryptPath("other.md", key: created.key)
        let stored = try #require(await server.data(otherPath))
        let opened = try VaultCrypto.decryptFile(stored, path: "other.md", key: created.key)
        #expect(opened == Data("# Other\nedited\n".utf8))
        let kept = await mac.local.data(long)
        #expect(kept == moved)
    }

    @Test func movingAFileWhoseRemoteVersionIsDamagedFailsOnlyThatPath() async throws {
        let fixture = try await twoDevicesWithOneFile()
        let (server, phone, key) = (fixture.server, fixture.phone, fixture.key)
        let stored = try VaultCrypto.encryptPath("a.md", key: key)
        var damaged = try #require(await server.data(stored))
        damaged[damaged.count - 1] ^= 1
        await server.put(stored, damaged)
        let text = try #require(await phone.local.data("a.md"))
        await phone.local.put("Moved/a.md", text)
        await phone.local.remove("a.md")
        await phone.edit("b.md", "# B\nedited on the phone\n")
        let report = try await phone.sync()  // does not throw
        #expect(report.uploaded.contains("b.md"))
        let local = await phone.local.data("Moved/a.md")
        #expect(local == text)
        let again = try await phone.sync()  // and does not throw the next time either
        #expect(again.failed.map(\.path).contains("a.md"))
        let remote = await server.data(stored)
        #expect(remote == damaged)  // the damaged remote file was not replaced or removed
        let kept = await phone.local.data("Moved/a.md")
        #expect(kept == text)
    }

    @Test func namesThatDoNotOpenAreNotADeletion() async throws {
        let fixture = try await twoDevicesWithOneFile()
        let (server, phone) = (fixture.server, fixture.phone)
        // A proxy changed the letter case of every name: the tokens have the right shape and do not open.
        for (path, data) in await storedFiles(server) {
            await server.remove(path)
            await server.put(path.uppercased(), data)
        }
        let before = await phone.local.files.mapValues(\.data)
        let report = try await phone.sync()
        #expect(report.deletedLocal.isEmpty)
        let after = await phone.local.files.mapValues(\.data)
        #expect(after == before)
        let trashed = await phone.local.trashed
        #expect(trashed.isEmpty)
    }

    // MARK: Incremental listings

    private struct StubListingAdapter: SyncAdapter {
        let listing: RemoteListing
        var identifier: String { "stub" }
        var capabilities: SyncCapabilities { [.conditionalWrite, .changeToken] }
        func list(since token: String?) async throws -> RemoteListing { listing }
        func stat(_ path: String) async throws -> RemoteFileInfo? { nil }
        func read(_ path: String) async throws -> RemoteFile { throw SyncAdapterError.notFound(path) }
        func write(_ path: String, data: Data, condition: WriteCondition) async throws -> RemoteFileInfo {
            throw SyncAdapterError.rejected("stub")
        }
        func move(from source: String, to destination: String) async throws -> RemoteFileInfo {
            throw SyncAdapterError.rejected("stub")
        }
        func delete(_ path: String, ifVersion version: String?) async throws {}
    }

    @Test func incrementalListingWithANameThatDoesNotOpenSaysNothingAboutDeletions() async throws {
        let server = InMemoryRemoteServer()
        let created = try await createVault(on: server)
        let key = created.key
        let header = try VaultHeader.parse(try #require(await server.data(VaultHeader.fileName)))
        let folder = try VaultCrypto.encryptPath("Dir", key: key)
        let file = try VaultCrypto.encryptPath("Dir/x.md", key: key)
        let leaf = String(file.split(separator: "/").last ?? "")
        // The file of "Dir" under another folder: the right shape, made for another parent, does not open.
        let lost = "\(try VaultCrypto.encryptComponent("Other", parent: "", key: key))/\(leaf)"
        let known = RemoteFileInfo(path: file, version: "v1", size: 80)
        let unknown = RemoteFileInfo(path: lost, version: "v2", size: 80)

        func listed(_ entries: [RemoteFileInfo]) async throws -> RemoteListing {
            let listing = RemoteListing(
                entries: entries, deleted: [folder, file], token: "42", isComplete: false, completeFolders: [folder])
            let adapter = try EncryptedSyncAdapter(
                inner: StubListingAdapter(listing: listing), key: key, header: header, random: SystemLockRandom())
            return try await adapter.list(since: "41")
        }

        let clean = try await listed([known])
        #expect(clean.deleted == ["Dir", "Dir/x.md"])
        #expect(clean.completeFolders == ["Dir"])
        #expect(clean.token == "42")

        let suspicious = try await listed([known, unknown])
        #expect(suspicious.deleted.isEmpty)
        #expect(suspicious.completeFolders.isEmpty)
        #expect(suspicious.token == nil)
        #expect(!suspicious.isComplete)
    }

    @Test func folderMovedOnTheServerDoesNotDeleteLocalFilesAndTheCursorStays() async throws {
        let server = InMemoryRemoteServer()
        let clock = TestClock()
        let created = try await createVault(on: server)
        let key = created.key
        let caps: SyncCapabilities = [.conditionalWrite, .changeToken]
        let mac = TestDevice(
            "Mac", clock: clock,
            adapter: try await VaultEncryption.unlock(
                InMemorySyncAdapter(server: server, capabilities: caps), key: key, configuration: fastEncryption),
            hooks: AdapterHooks())
        let phone = TestDevice(
            "Phone", clock: clock,
            adapter: try await VaultEncryption.unlock(
                InMemorySyncAdapter(server: server, capabilities: caps), key: key, configuration: fastEncryption),
            hooks: AdapterHooks())
        await mac.edit("Dir/x.md", "# X\n")
        await mac.edit("Dir/y.md", "# Y\n")
        try await mac.sync()
        try await phone.sync()
        try await phone.sync()  // the second run is an incremental one
        let before = await phone.engine.remoteToken
        #expect(before != nil)

        // The server (or another client) moves the folder: the old names go away, the files appear under a folder
        // whose name is for another parent, so their names do not open.
        let otherFolder = try VaultCrypto.encryptComponent("Other", parent: "", key: key)
        for name in ["Dir/x.md", "Dir/y.md"] {
            let path = try VaultCrypto.encryptPath(name, key: key)
            let data = try #require(await server.data(path))
            await server.remove(path)
            await server.put("\(otherFolder)/\(path.split(separator: "/").last ?? "")", data)
        }
        let files = await phone.local.files.mapValues(\.data)
        let report = try await phone.sync()
        #expect(report.deletedLocal.isEmpty)
        let after = await phone.local.files.mapValues(\.data)
        #expect(after == files)
        let trashed = await phone.local.trashed
        #expect(trashed.isEmpty)
        let cursor = await phone.engine.remoteToken
        #expect(cursor == nil)  // not moved past what was not understood: the next run lists everything again
    }
}
