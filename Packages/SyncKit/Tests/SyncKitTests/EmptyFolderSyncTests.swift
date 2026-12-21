import Foundation
import Testing
import VaultKit

@testable import SyncKit

/// Empty folders travel between devices (#982): two vaults on disk, each with its own engine, against one WebDAV
/// server in the process.
@Suite struct EmptyFolderSyncTests {
    private static let baseURL = URL(string: "http://fake.test/dav/vault/")!

    /// One device: a vault in a temporary folder, synchronized through WebDAV.
    private struct Device {
        let root: URL
        let vault: Vault
        let engine: SyncEngine

        func exists(_ path: String) -> Bool {
            var isFolder: ObjCBool = false
            return FileManager.default.fileExists(
                atPath: root.appendingPathComponent(path).path, isDirectory: &isFolder) && isFolder.boolValue
        }

        func makeFolder(_ path: String) throws {
            try FileManager.default.createDirectory(
                at: root.appendingPathComponent(path), withIntermediateDirectories: true)
        }
    }

    private func device(_ name: String, server: FakeWebDAVServer) async throws -> Device {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("folders-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let vault = try Vault.open(at: root)
        let adapter = try await adapter(server)
        let engine = SyncEngine(
            local: VaultLocalStore(vault: vault), adapter: adapter, storage: InMemoryStateStorage(),
            options: SyncOptions(deviceName: name))
        return Device(root: root, vault: vault, engine: engine)
    }

    @Test func anEmptyFolderCreatedOnOneDeviceAppearsOnTheOther() async throws {
        let server = FakeWebDAVServer()
        let mac = try await device("Mac", server: server)
        let phone = try await device("Phone", server: server)
        defer {
            try? FileManager.default.removeItem(at: mac.root)
            try? FileManager.default.removeItem(at: phone.root)
        }
        try mac.makeFolder("Projects/Empty")

        try await mac.engine.sync()
        try await phone.engine.sync()

        #expect(phone.exists("Projects/Empty"))
    }

    /// A plain WebDAV server, one whose folder ETags follow their content, and one like `note62d` with the list of
    /// changes (incremental listings).
    static let servers: [FakeWebDAVServer.Quirks] = [
        FakeWebDAVServer.Quirks(), FakeWebDAVServer.Quirks(folderETags: true),
        FakeWebDAVServer.Quirks(folderETags: true, changesFeed: true),
    ]

    @Test(arguments: servers)
    func deletionsAndRenamesOfEmptyFoldersReachTheOtherDevice(quirks: FakeWebDAVServer.Quirks) async throws {
        let server = FakeWebDAVServer(quirks: quirks)
        let mac = try await device("Mac", server: server)
        let phone = try await device("Phone", server: server)
        defer {
            try? FileManager.default.removeItem(at: mac.root)
            try? FileManager.default.removeItem(at: phone.root)
        }
        try mac.makeFolder("Areas/Health")
        try mac.makeFolder("Old/Empty")
        try await mac.engine.sync()
        try await phone.engine.sync()
        #expect(phone.exists("Old/Empty"))

        try FileManager.default.removeItem(at: phone.root.appendingPathComponent("Areas"))
        try FileManager.default.moveItem(
            at: phone.root.appendingPathComponent("Old"), to: phone.root.appendingPathComponent("New"))
        try await phone.engine.sync()
        try await mac.engine.sync()

        #expect(mac.exists("New/Empty"))
        let listing = try await adapter(server).list(since: nil)
        if quirks.folderETags {
            #expect(!mac.exists("Areas") && !mac.exists("Old"))
            #expect(listing.folders == ["New", "New/Empty"])
        } else {
            // A plain server cannot delete a folder safely (#1017): the deleted folders stay there and here.
            #expect(mac.exists("Areas/Health") && mac.exists("Old/Empty"))
            #expect(listing.folders == ["Areas", "Areas/Health", "New", "New/Empty", "Old", "Old/Empty"])
        }
    }

    /// The folder's ETag in `If-Match` is what keeps the file: the probe has to have proven that it follows every
    /// change below the folder, or the `DELETE` goes unconditioned and takes the file with it (#1015).
    @Test func theServerKeepsAFolderThatGotAFileRightBeforeItsDeletion() async throws {
        let server = FakeWebDAVServer(quirks: FakeWebDAVServer.Quirks(folderETags: true, changesFeed: true))
        let adapter = try await adapter(server)
        let profile = await adapter.profile
        try #require(profile.folderETagsDeep && profile.conditionalMatch)
        try await adapter.createFolder("Inbox")
        server.failBefore = { request in
            if request.method == "DELETE" { server.putSilently("Inbox/late.md", Data("late".utf8)) }
            return false
        }

        await #expect(throws: SyncAdapterError.preconditionFailed("Inbox")) { try await adapter.deleteFolder("Inbox") }
        #expect(server.fileData("Inbox/late.md") == Data("late".utf8))
        let deletion = server.recordedRequests().last { $0.method == "DELETE" }
        #expect(deletion?.headers["If-Match"] != nil)
        server.failBefore = nil
        await #expect(throws: SyncAdapterError.preconditionFailed("Inbox")) { try await adapter.deleteFolder("Inbox") }
    }

    @Test func onlyAFolderWithNothingButFinderLitterIsRemovedHere() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("folders-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = VaultLocalStore(vault: try Vault.open(at: root))
        for folder in ["Litter", "Nested/Child", "File"] { try await store.createFolder(folder) }
        try Data().write(to: root.appendingPathComponent("Litter/.DS_Store"))
        try Data("x".utf8).write(to: root.appendingPathComponent("File/a.md"))

        #expect(try await store.removeEmptyFolder("Litter"))
        #expect(try await !store.removeEmptyFolder("Nested"))
        #expect(try await !store.removeEmptyFolder("File"))
        #expect(try await store.removeEmptyFolder("Missing"))
        #expect(try await !store.folderExists("Litter"))
        #expect(try await store.folderExists("Nested/Child"))
        #expect(try await store.scanWithFolders().folders?.sorted() == ["File", "Nested", "Nested/Child"])
    }

    /// Renaming a folder only in case (`Old` to `old`) on a case-insensitive volume: the old spelling is gone here,
    /// so it goes from the server, and the server keeps one folder (one that deletes folders safely, #1017).
    @Test func aRenameOnlyInCaseLeavesOneFolderOnTheServer() async throws {
        let server = FakeWebDAVServer(quirks: FakeWebDAVServer.Quirks(folderETags: true))
        let mac = try await device("Mac", server: server)
        defer { try? FileManager.default.removeItem(at: mac.root) }
        try mac.makeFolder("Area/Old")
        try await mac.engine.sync()
        let old = mac.root.appendingPathComponent("Area/Old").path
        let new = mac.root.appendingPathComponent("Area/old").path
        #expect(rename(old, new) == 0)
        let names = try FileManager.default.contentsOfDirectory(atPath: mac.root.appendingPathComponent("Area").path)
        try #require(names == ["old"])

        let report = try await mac.engine.sync()
        #expect(report.foldersDeletedRemote == ["Area/Old"])
        #expect(report.foldersCreatedRemote == ["Area/old"])
        let listing = try await adapter(server).list(since: nil)
        #expect(listing.folders == ["Area", "Area/old"])
        #expect(try await mac.engine.sync().madeNoChanges)
    }

    /// A rename only in case against a server that folds case too: `MKCOL Old` answers for `old`, so `Old` waits
    /// until `old` is gone and is made by the next run; the folder here is never deleted.
    @Test func aRenameOnlyInCaseSurvivesAServerThatFoldsCase() async throws {
        let server = FakeWebDAVServer(quirks: FakeWebDAVServer.Quirks(folderETags: true, foldsCase: true))
        let mac = try await device("Mac", server: server)
        defer { try? FileManager.default.removeItem(at: mac.root) }
        try mac.makeFolder("Area/old")
        try await mac.engine.sync()
        let area = mac.root.appendingPathComponent("Area")
        #expect(rename(area.appendingPathComponent("old").path, area.appendingPathComponent("Old").path) == 0)

        let first = try await mac.engine.sync()
        #expect(first.deferred == ["Area/Old"])
        try await mac.engine.sync()
        #expect(try FileManager.default.contentsOfDirectory(atPath: area.path) == ["Old"])
        #expect(try await adapter(server).list(since: nil).folders == ["Area", "Area/Old"])
        #expect(try await mac.engine.sync().madeNoChanges)
    }

    /// The same rename made on the server (`old` to `Old`): the folder here follows it and is never taken for
    /// deleted on either side.
    @Test(arguments: servers)
    func aRenameOnlyInCaseOnTheServerReachesThisDevice(quirks: FakeWebDAVServer.Quirks) async throws {
        let server = FakeWebDAVServer(quirks: quirks)
        let mac = try await device("Mac", server: server)
        defer { try? FileManager.default.removeItem(at: mac.root) }
        try mac.makeFolder("Area/old")
        try await mac.engine.sync()
        let other = try await adapter(server)
        // Deleted by any client, also on a server where this app would keep it (#1017).
        _ = try await server.send(
            WebDAVRequest(method: "DELETE", url: Self.baseURL.appendingPathComponent("Area/old/")))
        try await other.createFolder("Area/Old")
        let area = mac.root.appendingPathComponent("Area")
        let localFoldsCase = FileManager.default.fileExists(atPath: area.appendingPathComponent("OLD").path)

        // On a volume that folds case (APFS) the old spelling goes first and the new one waits for it, keeping
        // the change cursor for the next run; a case-sensitive volume (Linux) holds both spellings at once.
        #expect(try await mac.engine.sync().deferred == (localFoldsCase ? ["Area/Old"] : []))
        try await mac.engine.sync()
        let names = try FileManager.default.contentsOfDirectory(atPath: mac.root.appendingPathComponent("Area").path)
        #expect(names == ["Old"])
        #expect(try await other.list(since: nil).folders == ["Area", "Area/Old"])
        #expect(try await mac.engine.sync().madeNoChanges)
    }

    /// A collection named in NFD cannot be addressed by its NFC form: it is a listing problem, not a folder.
    @Test func aFolderNamedInNFDIsReportedNotSynchronized() async throws {
        let server = FakeWebDAVServer()
        let adapter = try await adapter(server)
        _ = try await server.send(
            WebDAVRequest(method: "MKCOL", url: URL(string: "http://fake.test/dav/vault/Cafe%CC%81")!, body: nil))
        try await adapter.createFolder("Fine")
        let listing = try await adapter.list(since: nil)
        #expect(listing.folders == ["Fine"])
        #expect(await adapter.listingProblems() == [ListingIssue(kind: .nameNotNFC, name: "Cafe\u{301}")])
    }

    /// The repair of a name in NFD replaces a file; a collection of that name is refused, nothing is deleted.
    @Test func theNameRepairNeverDeletesAFolderNamedInNFD() async throws {
        let server = FakeWebDAVServer()
        let adapter = try await adapter(server)
        let folder = "http://fake.test/dav/vault/Cafe%CC%81"
        _ = try await server.send(WebDAVRequest(method: "MKCOL", url: URL(string: folder)!))
        _ = try await server.send(
            WebDAVRequest(method: "PUT", url: URL(string: folder + "/note.md")!, body: Data("keep".utf8)))

        await #expect(throws: SyncAdapterError.self) {
            try await adapter.removeUnaddressableName(ListingIssue(kind: .nameNotNFC, name: "Cafe\u{301}"))
        }
        #expect(!server.recordedRequests().contains { $0.method == "DELETE" && $0.url.absoluteString.contains("Cafe") })
        #expect(server.fileData("Cafe\u{301}/note.md") == Data("keep".utf8))
    }

    /// The probe gets a clock that stands still: the in-process server answers at once, but on a busy machine the
    /// real clock can pass a second during the probe, which then (rightly) does not trust the folder ETags (#1015).
    private func adapter(_ server: FakeWebDAVServer) async throws -> WebDAVAdapter {
        let credentials = StaticCredentialProvider(nil)
        let noSleep: @Sendable (TimeInterval) async -> Void = { _ in }
        let profile = try await WebDAVAdapter.probe(
            baseURL: Self.baseURL, credentials: credentials, transport: server, sleep: noSleep,
            now: { Date(timeIntervalSince1970: 1_000_000) })
        return WebDAVAdapter(
            baseURL: Self.baseURL, credentials: credentials, profile: profile, transport: server, sleep: noSleep)
    }
}
