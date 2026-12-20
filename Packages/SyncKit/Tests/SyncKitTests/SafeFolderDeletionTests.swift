import Foundation
import Testing
import VaultKit

@testable import SyncKit

/// A folder is deleted on the server only where a file put into it meanwhile cannot go with it (#1017). Every clock
/// here is a test clock: a "slow" probe is one whose clock moves a second for every reading.
@Suite struct SafeFolderDeletionTests {
    private static let baseURL = URL(string: "http://fake.test/dav/vault/")!

    private final class SlowClock: @unchecked Sendable {
        private let lock = NSLock()
        private var seconds = 0.0

        func now() -> Date {
            lock.withLock {
                seconds += 1
                return Date(timeIntervalSince1970: 1_000_000 + seconds)
            }
        }
    }

    private func adapter(_ server: FakeWebDAVServer, slow: Bool) async throws -> WebDAVAdapter {
        let credentials = StaticCredentialProvider(nil)
        let clock = SlowClock()
        let now: @Sendable () -> Date = { slow ? clock.now() : Date(timeIntervalSince1970: 1_000_000) }
        let profile = try await WebDAVAdapter.probe(
            baseURL: Self.baseURL, credentials: credentials, transport: server, sleep: { _ in }, now: now)
        return WebDAVAdapter(
            baseURL: Self.baseURL, credentials: credentials, profile: profile, transport: server, sleep: { _ in })
    }

    /// Puts a file into `Inbox` right before the first request that `matches`, like another device would.
    private func lateFile(on server: FakeWebDAVServer, before matches: @escaping @Sendable (WebDAVRequest) -> Bool) {
        server.failBefore = { request in
            if matches(request), server.fileData("Inbox/late.md") == nil {
                server.putSilently("Inbox/late.md", Data("late".utf8))
            }
            return false
        }
    }

    // MARK: WebDAV adapter

    /// A plain server, and one with deep folder ETags whose probe was too slow to prove them.
    typealias Unproven = (quirks: FakeWebDAVServer.Quirks, slow: Bool)
    static let unprovenServers: [Unproven] = [
        (FakeWebDAVServer.Quirks(), false), (FakeWebDAVServer.Quirks(folderETags: true), true),
        (FakeWebDAVServer.Quirks(folderETags: true, changesFeed: true), true),
    ]

    @Test(arguments: unprovenServers)
    func aServerThatCannotDeleteSafelyKeepsTheFolder(server: Unproven) async throws {
        let fake = FakeWebDAVServer(quirks: server.quirks)
        let adapter = try await adapter(fake, slow: server.slow)
        #expect(await !adapter.profile.deletesFoldersSafely)
        try await adapter.createFolder("Inbox")
        lateFile(on: fake) { $0.method == "DELETE" && $0.url.path.hasSuffix("Inbox") }

        #expect(try await !adapter.deleteFolder("Inbox"))
        #expect(!fake.recordedRequests().contains { $0.method == "DELETE" && $0.url.path.hasSuffix("Inbox") })
        #expect(try await adapter.list(since: nil).folders == ["Inbox"])
    }

    /// `note62d` deletes only an empty folder when asked to: no folder ETag and no timed probe is needed.
    @Test func note62dDeletesOnlyAnEmptyFolderAlsoAfterASlowProbe() async throws {
        let fake = FakeWebDAVServer(quirks: FakeWebDAVServer.Quirks(changesFeed: true, deletesOnlyIfEmpty: true))
        let adapter = try await adapter(fake, slow: true)
        let profile = await adapter.profile
        #expect(!profile.folderETagsDeep)
        try #require(profile.deletesFoldersSafely)
        try await adapter.createFolder("Inbox")
        lateFile(on: fake) { $0.method == "DELETE" }

        await #expect(throws: SyncAdapterError.preconditionFailed("Inbox")) { try await adapter.deleteFolder("Inbox") }
        #expect(fake.fileData("Inbox/late.md") == Data("late".utf8))
        fake.failBefore = nil
        fake.removeSilently("Inbox/late.md")
        #expect(try await adapter.deleteFolder("Inbox"))
        let deletions = fake.recordedRequests().filter { $0.method == "DELETE" && $0.url.path.hasSuffix("Inbox") }
        #expect(deletions.count == 2 && deletions.allSatisfy { $0.headers["X-Note62-Delete-If-Empty"] == "1" })
        #expect(try await adapter.list(since: nil).folders.isEmpty)
    }

    // MARK: S3

    /// Deleting the marker never takes a key below it, so S3 deletes the folder and the late file stays.
    @Test func anS3FileWrittenRightBeforeTheMarkerDeletionStays() async throws {
        let server = FakeS3Server(configuration: FakeS3Server.configuration())
        let adapter = try await S3Endpoint.fake(server).adapter()
        try await adapter.createFolder("Inbox")
        server.failBefore = { request in
            let marker = request.method == "DELETE" && request.url.absoluteString.hasSuffix("Inbox/")
            if marker, server.data("vault/Inbox/late.md") == nil {
                server.put("vault/Inbox/late.md", Data("late".utf8))
            }
            return false
        }

        #expect(try await adapter.deleteFolder("Inbox"))
        #expect(server.data("vault/Inbox/late.md") == Data("late".utf8))
        #expect(try await adapter.list(since: nil).entries.map(\.path) == ["Inbox/late.md"])
    }

    // MARK: Engine

    private struct Device {
        let root: URL
        let engine: SyncEngine

        func exists(_ path: String) -> Bool {
            FileManager.default.fileExists(atPath: root.appendingPathComponent(path).path)
        }
    }

    private func device(
        _ server: FakeWebDAVServer, root: URL? = nil, storage: InMemoryStateStorage = InMemoryStateStorage(),
        options: SyncOptions = SyncOptions(deviceName: "Mac")
    ) async throws -> Device {
        let root = root ?? FileManager.default.temporaryDirectory.appendingPathComponent("kept-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let engine = SyncEngine(
            local: VaultLocalStore(vault: try Vault.open(at: root)), adapter: try await adapter(server, slow: false),
            storage: storage, options: options)
        return Device(root: root, engine: engine)
    }

    /// The folder deleted here stays on a plain server without an error; it is not made here again, the next run
    /// has nothing to do, and a file another device puts into it later comes here with its folder.
    @Test func theEngineLeavesAFolderItCannotDeleteSafelyWithoutAnError() async throws {
        let server = FakeWebDAVServer()
        let mac = try await device(server)
        defer { try? FileManager.default.removeItem(at: mac.root) }
        try FileManager.default.createDirectory(
            at: mac.root.appendingPathComponent("Old/Empty"), withIntermediateDirectories: true)
        try await mac.engine.sync()
        try FileManager.default.removeItem(at: mac.root.appendingPathComponent("Old"))

        let report = try await mac.engine.sync()
        #expect(report.failed.isEmpty && report.deferred.isEmpty && report.foldersDeletedRemote.isEmpty)
        #expect(!mac.exists("Old"))
        #expect(!server.recordedRequests().contains { $0.method == "DELETE" && $0.url.path.contains("Old") })
        #expect(try await adapter(server, slow: false).list(since: nil).folders == ["Old", "Old/Empty"])
        #expect(try await mac.engine.sync().madeNoChanges)
        #expect(!mac.exists("Old"))

        server.putSilently("Old/Empty/late.md", Data("late".utf8))
        try await mac.engine.sync()
        #expect(try Data(contentsOf: mac.root.appendingPathComponent("Old/Empty/late.md")) == Data("late".utf8))
    }

    /// Many folders deleted here and kept by the server pass the safeguard once (the user's choice); the runs after
    /// it do not count them as deleted again.
    @Test func keptFoldersDoNotTripTheSafeguardAgain() async throws {
        let server = FakeWebDAVServer()
        let storage = InMemoryStateStorage()
        let mac = try await device(server, storage: storage)
        defer { try? FileManager.default.removeItem(at: mac.root) }
        let names = (1...12).map { "Folder \($0)" }
        for name in names {
            try FileManager.default.createDirectory(
                at: mac.root.appendingPathComponent(name), withIntermediateDirectories: true)
        }
        try await mac.engine.sync()
        for name in names { try FileManager.default.removeItem(at: mac.root.appendingPathComponent(name)) }
        await #expect(throws: SyncError.self) { try await mac.engine.sync() }

        var allowing = SyncOptions(deviceName: "Mac")
        allowing.allowMassLocalDeletion = true
        try await device(server, root: mac.root, storage: storage, options: allowing).engine.sync()
        #expect(try await mac.engine.sync().madeNoChanges)
        #expect(await storage.loadState()?.keptRemoteFolders == names.sorted())

        // Back here and gone from the server: the safeguard counts them again.
        for name in names {
            try FileManager.default.createDirectory(
                at: mac.root.appendingPathComponent(name), withIntermediateDirectories: true)
            _ = try await server.send(
                WebDAVRequest(method: "DELETE", url: Self.baseURL.appendingPathComponent(name + "/")))
        }
        await #expect(throws: SyncError.self) { try await mac.engine.sync() }
        for name in names {
            #expect(FileManager.default.fileExists(atPath: mac.root.appendingPathComponent(name).path))
        }
    }
}
