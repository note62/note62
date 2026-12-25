import Foundation
import Testing

@testable import SyncKit

/// Empty folders over S3 (zero-byte `folder/` markers) and in an encrypted vault (encrypted names), #982 part 2.
@Suite struct FolderBackendTests {
    let clock = TestClock()

    private func s3Device(_ name: String, _ endpoint: S3Endpoint) -> TestDevice {
        TestDevice(name, clock: clock, adapter: endpoint.adapter(), hooks: AdapterHooks())
    }

    // MARK: S3

    @Test func onlyEmptyMarkersAreFoldersOfAnS3Listing() async throws {
        let server = FakeS3Server(configuration: FakeS3Server.configuration())
        let adapter = try await S3Endpoint.fake(server).adapter()
        #expect(adapter.capabilities.contains(.folders))
        server.put("vault/Notes/a.md", Data("a".utf8))
        try await adapter.createFolder("Projects/Empty")
        server.put("vault/.git/", Data())
        server.put("vault/.trash/Old/", Data())
        server.put("vault/Odd/", Data("not a marker".utf8))
        server.put("vault/Bad//", Data())

        #expect(server.data("vault/Projects/") == Data())
        #expect(server.data("vault/Projects/Empty/") == Data())
        let listing = try await adapter.list(since: nil)
        #expect(listing.entries.map(\.path) == ["Notes/a.md"])
        // `Notes` holds a file but has no marker: it is no folder of the listing (the engine makes its marker).
        #expect(listing.folders == ["Projects", "Projects/Empty"])
        #expect(await adapter.listingProblems().isEmpty)
    }

    @Test func anS3MarkerIsDeletedOnlyWhenNothingIsBelowIt() async throws {
        let server = FakeS3Server(configuration: FakeS3Server.configuration())
        let adapter = try await S3Endpoint.fake(server).adapter()
        try await adapter.createFolder("Projects/Empty")
        _ = try await adapter.write("Projects/Notes/n.md", data: Data("n".utf8), condition: .createOnly)

        await #expect(throws: SyncAdapterError.preconditionFailed("Projects")) {
            try await adapter.deleteFolder("Projects")
        }
        try await adapter.deleteFolder("Projects/Empty")
        await #expect(throws: SyncAdapterError.preconditionFailed("Projects")) {
            try await adapter.deleteFolder("Projects")
        }
        try await adapter.delete("Projects/Notes/n.md", ifVersion: nil)
        try await adapter.deleteFolder("Projects")
        try await adapter.deleteFolder("Missing")
        #expect(server.keys().filter { !$0.hasPrefix("vault/.note62-probe") }.isEmpty)
    }

    /// A service with conditional writes and one without them (the marker is looked at first).
    static let s3Services: [FakeS3Server.Quirks] = [
        FakeS3Server.Quirks(), FakeS3Server.Quirks(honorsPutConditions: false),
    ]

    /// An object with content under the marker's name is no marker: it is never overwritten, and the empty folder here
    /// is not taken for synchronized (it would be read as deleted on the server in the next run).
    @Test(arguments: s3Services)
    func anObjectWithContentUnderTheMarkerNameIsNoFolder(quirks: FakeS3Server.Quirks) async throws {
        let server = FakeS3Server(configuration: FakeS3Server.configuration(), quirks: quirks)
        let endpoint = try await S3Endpoint.fake(server)
        server.put("vault/Odd/", Data("not a marker".utf8))
        await #expect(throws: SyncAdapterError.self) { try await endpoint.adapter().createFolder("Odd") }

        let mac = s3Device("Mac", endpoint)
        await mac.local.makeFolder("Odd")
        let first = try await mac.sync()
        #expect(first.foldersCreatedRemote.isEmpty && first.failed.map(\.path) == ["Odd"])
        try await mac.sync()
        #expect(await mac.local.folders == ["Odd"])
        #expect(server.data("vault/Odd/") == Data("not a marker".utf8))
    }

    /// A marker replaced by an object with content after the listing is not deleted with the folder.
    @Test(arguments: s3Services)
    func aMarkerReplacedByAnObjectWithContentIsNotDeleted(quirks: FakeS3Server.Quirks) async throws {
        let server = FakeS3Server(configuration: FakeS3Server.configuration(), quirks: quirks)
        let adapter = try await S3Endpoint.fake(server).adapter()
        try await adapter.createFolder("Projects")
        server.put("vault/Projects/", Data("content".utf8))

        await #expect(throws: SyncAdapterError.self) { try await adapter.deleteFolder("Projects") }
        #expect(server.data("vault/Projects/") == Data("content".utf8))
    }

    /// A marker named in NFD is a listing problem under its own name (with the slash). The repair of a file name
    /// refuses it, also when the vault has a file of the name without the slash: it would delete a missing object,
    /// report success, and the marker would stay.
    @Test func anS3MarkerNamedInNFDIsReportedNotSynchronizedNorRepairedAsAFile() async throws {
        let server = FakeS3Server(configuration: FakeS3Server.configuration())
        let endpoint = try await S3Endpoint.fake(server)
        let adapter = endpoint.adapter()
        server.put("vault/Cafe\u{301}.md/", Data())
        let listing = try await adapter.list(since: nil)
        #expect(listing.folders.isEmpty)
        let issue = ListingIssue(kind: .nameNotNFC, name: "Cafe\u{301}.md/")
        #expect(await adapter.listingProblems() == [issue])
        await #expect(throws: SyncAdapterError.self) { try await adapter.removeUnaddressableName(issue) }

        let mac = s3Device("Mac", endpoint)
        await mac.edit("Caf\u{E9}.md", "local\n")
        await #expect(throws: (any Error).self) { try await mac.engine.replaceRemoteName(issue) }
        #expect(server.data("vault/Cafe\u{301}.md/") == Data())
        #expect(!server.recordedRequests().contains { $0.method == "DELETE" && $0.url.path.contains("Cafe") })
    }

    @Test func emptyFoldersTravelOverS3AndAFolderEmptiedOfItsFilesStays() async throws {
        let server = FakeS3Server(configuration: FakeS3Server.configuration())
        let endpoint = try await S3Endpoint.fake(server)
        let mac = s3Device("Mac", endpoint)
        let phone = s3Device("Phone", endpoint)
        await mac.local.makeFolder("Projects/Empty")
        await mac.edit("Inbox/a.md", "a\n")
        await mac.edit("keep.md", "k\n")
        try await mac.sync()
        try await phone.sync()
        #expect(await phone.local.folders == ["Inbox", "Projects", "Projects/Empty"])
        #expect(server.data("vault/Inbox/") == Data())

        // The last file of a folder goes: the folder stays on both devices, as it does on a disk.
        await phone.local.remove("Inbox/a.md")
        try await phone.sync()
        try await mac.sync()
        #expect(await mac.local.folders == ["Inbox", "Projects", "Projects/Empty"])
        #expect(await mac.local.paths() == ["keep.md"])

        // The folders themselves go.
        await phone.local.removeFolder("Projects")
        try await phone.sync()
        try await mac.sync()
        #expect(await mac.local.folders == ["Inbox"])
        #expect(server.keys().filter { $0.hasSuffix("/") } == ["vault/Inbox/"])
        #expect(try await mac.sync().madeNoChanges)
    }

    @Test func aFileAddedOverS3KeepsTheFolderAnotherDeviceDeleted() async throws {
        let server = FakeS3Server(configuration: FakeS3Server.configuration())
        let endpoint = try await S3Endpoint.fake(server)
        let mac = s3Device("Mac", endpoint)
        let phone = s3Device("Phone", endpoint)
        await mac.local.makeFolder("Inbox")
        try await mac.sync()
        try await phone.sync()

        await mac.local.removeFolder("Inbox")
        await phone.edit("Inbox/new.md", "typed on the phone\n")
        try await mac.sync()
        try await phone.sync()
        try await mac.sync()

        #expect(await mac.local.data("Inbox/new.md") == Data("typed on the phone\n".utf8))
        #expect(server.data("vault/Inbox/") == Data())
    }

    // MARK: Encryption

    /// An encrypted name: Base64URL of at least the shortest token.
    private static func isToken(_ name: Substring) -> Bool {
        name.count >= 23 && name.utf8.allSatisfy(Base64URL.isAlphabet)
    }

    private func encryptedDevices(
        _ adapter: any SyncAdapter, reopen second: any SyncAdapter
    ) async throws -> (TestDevice, TestDevice) {
        let created = try await VaultEncryption.create(
            on: adapter, password: testPassword, configuration: fastEncryption)
        let opened = try await VaultEncryption.unlock(second, password: testPassword, configuration: fastEncryption)
        #expect(created.adapter.capabilities.contains(.folders))
        return (
            TestDevice("Mac", clock: clock, encrypted: created.adapter),
            TestDevice("Phone", clock: clock, encrypted: opened.adapter)
        )
    }

    @Test func encryptedFolderNamesNeverReachTheServerInPlainText() async throws {
        let server = InMemoryRemoteServer()
        let capabilities = SyncCapabilities.full.union(.folders)
        let (mac, phone) = try await encryptedDevices(
            InMemorySyncAdapter(server: server, capabilities: capabilities),
            reopen: InMemorySyncAdapter(server: server, capabilities: capabilities))
        await mac.local.makeFolder("Tajné/Prázdná složka")

        try await mac.sync()
        try await phone.sync()
        #expect(await phone.local.folders == ["Tajné", "Tajné/Prázdná složka"])
        let stored = await server.folderPaths()
        #expect(stored.count == 2)
        for path in stored {
            #expect(path.split(separator: "/").allSatisfy(Self.isToken))
        }

        await phone.local.removeFolder("Tajné")
        try await phone.sync()
        try await mac.sync()
        #expect(await mac.local.folders.isEmpty)
        #expect(await server.folderPaths().isEmpty)
    }

    @Test func encryptedFolderNamesOverS3AreTokens() async throws {
        let server = FakeS3Server(configuration: FakeS3Server.configuration())
        let endpoint = try await S3Endpoint.fake(server)
        let (mac, phone) = try await encryptedDevices(endpoint.adapter(), reopen: endpoint.adapter())
        await mac.local.makeFolder("Plán/Rok 2027")

        try await mac.sync()
        try await phone.sync()
        #expect(await phone.local.folders == ["Plán", "Plán/Rok 2027"])
        let markers = server.keys().filter { $0.hasSuffix("/") }
        #expect(markers.count == 2)
        for marker in markers {
            let components = marker.dropFirst("vault/".count).dropLast().split(separator: "/")
            #expect(components.allSatisfy(Self.isToken))
        }
    }

    /// An empty folder of the store that is not one of this vault (the `.note62` collection a conversion check leaves)
    /// is left out without a word, a foreign file in such a folder is still reported; a folder that has the shape of
    /// an encrypted name and does not open makes the listing say nothing about deletions.
    @Test func foreignFoldersAreLeftOutAndUnopenableOnesReported() async throws {
        let server = InMemoryRemoteServer()
        let created = try await VaultEncryption.create(
            on: InMemorySyncAdapter(server: server, capabilities: SyncCapabilities.full.union(.folders)),
            password: testPassword, configuration: fastEncryption)
        await server.makeFolder(".note62")
        await server.makeFolder("Foreign")
        var listing = try await created.adapter.list(since: nil)
        #expect(listing.folders.isEmpty && listing.isComplete)
        #expect(await created.adapter.listingProblems().isEmpty)
        _ = await server.put("Foreign/readme.txt", Data("x".utf8))
        listing = try await created.adapter.list(since: nil)
        let foreignFile = ListingIssue(kind: .foreignName, name: "Foreign/readme.txt")
        #expect(await created.adapter.listingProblems() == [foreignFile])

        let lost = String(repeating: "A", count: 30)
        await server.makeFolder(lost)
        listing = try await created.adapter.list(since: nil)
        #expect(listing.folders.isEmpty && !listing.isComplete && listing.token == nil)
        #expect(await created.adapter.listingProblems().contains(ListingIssue(kind: .unopenableName, name: lost)))
    }
}
