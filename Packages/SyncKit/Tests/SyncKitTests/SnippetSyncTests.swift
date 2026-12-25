import Foundation
import Testing
import VaultKit

@testable import SyncKit

/// The CSS snippets of a vault (`.note62/snippets/*.css`, #1009) travel with the notes on every backend; the rest of
/// `.note62/` stays on the device. Two vaults on disk, each with its own engine, against one server in the process.
@Suite struct SnippetSyncTests {
    private static let webDAVBase = URL(string: "http://fake.test/dav/vault/")!

    /// One device: a vault in a temporary folder and an engine over any adapter.
    private struct Device {
        let root: URL
        let engine: SyncEngine

        func url(_ path: String) -> URL { root.appendingPathComponent(path) }

        func write(_ path: String, _ text: String) throws {
            try FileManager.default.createDirectory(
                at: url(path).deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url(path))
        }

        func text(_ path: String) -> String? {
            (try? Data(contentsOf: url(path))).flatMap { String(data: $0, encoding: .utf8) }
        }

        func exists(_ path: String) -> Bool { FileManager.default.fileExists(atPath: url(path).path) }

        func remove(_ path: String) throws { try FileManager.default.removeItem(at: url(path)) }

        @discardableResult func sync() async throws -> SyncReport { try await engine.sync() }
    }

    private func device(
        _ name: String, adapter: any SyncAdapter, history: (any SyncHistory)? = nil,
        options configure: ((inout SyncOptions) -> Void)? = nil
    ) throws -> Device {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("snippets-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        var options = SyncOptions(deviceName: name)
        configure?(&options)
        let engine = SyncEngine(
            local: VaultLocalStore(vault: try Vault.open(at: root)), adapter: adapter,
            storage: InMemoryStateStorage(), history: history ?? NoSyncHistory(), options: options)
        return Device(root: root, engine: engine)
    }

    private func webDAV(_ server: FakeWebDAVServer) async throws -> WebDAVAdapter {
        let credentials = StaticCredentialProvider(nil)
        let noSleep: @Sendable (TimeInterval) async -> Void = { _ in }
        let profile = try await WebDAVAdapter.probe(
            baseURL: Self.webDAVBase, credentials: credentials, transport: server, sleep: noSleep)
        return WebDAVAdapter(
            baseURL: Self.webDAVBase, credentials: credentials, profile: profile, transport: server, sleep: noSleep)
    }

    /// Two adapters of one server: the backends of `docs/06-sync.md`.
    enum Backend: String, CaseIterable, Sendable {
        case inMemory, webDAV, s3, encrypted

        func adapters() async throws -> (first: any SyncAdapter, second: any SyncAdapter) {
            let tests = SnippetSyncTests()
            switch self {
            case .inMemory:
                let server = InMemoryRemoteServer()
                return (InMemorySyncAdapter(server: server), InMemorySyncAdapter(server: server))
            case .webDAV:
                let server = FakeWebDAVServer()
                return (try await tests.webDAV(server), try await tests.webDAV(server))
            case .s3:
                let server = FakeS3Server(configuration: FakeS3Server.configuration())
                let endpoint = try await S3Endpoint.fake(server)
                return (endpoint.adapter(), endpoint.adapter())
            case .encrypted:
                let server = InMemoryRemoteServer()
                let created = try await createVault(on: server)
                let opened = try await openVault(on: server)
                return (created.adapter, opened.adapter)
            }
        }
    }

    private func devices(_ backend: Backend) async throws -> (mac: Device, phone: Device) {
        let (first, second) = try await backend.adapters()
        return (try device("Mac", adapter: first), try device("Phone", adapter: second))
    }

    // MARK: Paths

    @Test func onlyCSSFilesDirectlyInTheFolderAreSnippets() {
        #expect(SnippetPaths.isSnippet(".note62/snippets/wide.css"))
        #expect(SnippetPaths.isSnippet(".note62/snippets/Šířka.CSS"))
        #expect(!SnippetPaths.isSnippet(".note62/snippets/wide.txt"))
        #expect(!SnippetPaths.isSnippet(".note62/snippets/.css"))
        #expect(!SnippetPaths.isSnippet(".note62/snippets/.hidden.css"))
        #expect(!SnippetPaths.isSnippet(".note62/snippets/nested/wide.css"))
        #expect(!SnippetPaths.isSnippet(".note62/other/wide.css"))
        #expect(!SnippetPaths.isSnippet("snippets/wide.css"))
        #expect(!SnippetPaths.isSnippet(".note62/settings.json"))
        #expect(!SnippetPaths.isSnippet(".note62/snippets/"))
    }

    // MARK: Backends

    @Test(arguments: Backend.allCases)
    func aSnippetIsAddedEditedAndDeletedOnOtherDevices(backend: Backend) async throws {
        let (mac, phone) = try await devices(backend)
        defer { for device in [mac, phone] { try? FileManager.default.removeItem(at: device.root) } }
        let path = ".note62/snippets/wide.css"

        try mac.write(path, "body { max-width: 60em; }\n")
        let added = try await mac.sync()
        #expect(added.uploaded == [path])
        try await phone.sync()
        #expect(phone.text(path) == "body { max-width: 60em; }\n")

        // An edit (a different size, so that it never looks unchanged).
        try mac.write(path, "body { max-width: 80em; margin: 0 auto; }\n")
        try await mac.sync()
        try await phone.sync()
        #expect(phone.text(path) == "body { max-width: 80em; margin: 0 auto; }\n")

        // Something stays: a server that lists no file at all is asked about (#1269).
        try mac.write("Note.md", "stays\n")
        try await mac.sync()
        try await phone.sync()
        try phone.remove(path)
        let deleted = try await phone.sync()
        #expect(deleted.deletedRemote == [path])
        try await mac.sync()
        #expect(!mac.exists(path))
    }

    @Test(arguments: Backend.allCases)
    func nothingElseOfTheMetadataFolderTravels(backend: Backend) async throws {
        let (mac, phone) = try await devices(backend)
        defer { for device in [mac, phone] { try? FileManager.default.removeItem(at: device.root) } }
        try mac.write(".note62/snippets/a.css", "a { color: red; }\n")
        try mac.write(".note62/snippets/readme.txt", "not css\n")
        try mac.write(".note62/snippets/nested/b.css", "b {}\n")
        try mac.write(".note62/settings.json", "{}\n")
        try mac.write(".note62/other/c.css", "c {}\n")
        try mac.write("Note.md", "hello\n")

        let report = try await mac.sync()
        #expect(Set(report.uploaded) == [".note62/snippets/a.css", "Note.md"])
        try await phone.sync()
        #expect(phone.exists(".note62/snippets/a.css"))
        for path in [".note62/snippets/readme.txt", ".note62/snippets/nested/b.css", ".note62/settings.json"] {
            #expect(!phone.exists(path), "\(path)")
        }
        #expect(!phone.exists(".note62/other/c.css"))
    }

    // MARK: Conflicts

    @Test func aSnippetEditedOnBothSidesKeepsBothVersionsLikeANote() async throws {
        let (mac, phone) = try await devices(.inMemory)
        defer { for device in [mac, phone] { try? FileManager.default.removeItem(at: device.root) } }
        let path = ".note62/snippets/theme.css"
        try mac.write(path, "a {}\nb {}\nc {}\nd {}\ne {}\n")
        try await mac.sync()
        try await phone.sync()

        try mac.write(path, "AA {}\nb {}\nc {}\nd {}\ne {}\n")
        try phone.write(path, "a {}\nb {}\nc {}\nd {}\nEE {}\n")
        try await mac.sync()
        let conflicted = try await phone.sync()
        // Not a Markdown note, so no merge: the local version stays, the other one is kept as a copy (a snippet too).
        let copy = try #require(conflicted.conflicts.first)
        #expect(conflicted.conflicts.map(\.path) == [path])
        #expect(phone.text(path) == "a {}\nb {}\nc {}\nd {}\nEE {}\n")
        #expect(phone.text(copy.copyPath) == "AA {}\nb {}\nc {}\nd {}\ne {}\n")
        #expect(SnippetPaths.isSnippet(copy.copyPath))
    }

    // MARK: Limits of the app (#995)

    @Test func aSnippetOverTheLimitOfTheAppIsNeitherUploadedNorApplied() async throws {
        let server = InMemoryRemoteServer()
        let mac = try device("Mac", adapter: InMemorySyncAdapter(server: server))
        let phone = try device("Phone", adapter: InMemorySyncAdapter(server: server))
        defer { for device in [mac, phone] { try? FileManager.default.removeItem(at: device.root) } }
        let big = String(repeating: "a { color: red; }\n", count: 8000)  // about 144 KB
        #expect(Int64(big.utf8.count) > SnippetPaths.maxBytes)
        try mac.write(".note62/snippets/big.css", big)
        try mac.write(".note62/snippets/ok.css", "ok {}\n")

        let report = try await mac.sync()
        #expect(report.skipped == [".note62/snippets/big.css"])
        #expect(report.uploaded == [".note62/snippets/ok.css"])

        // A remote file over the limit (written by a client without the rule) is not applied either.
        await server.put(".note62/snippets/remote-big.css", big)
        try await phone.sync()
        #expect(!phone.exists(".note62/snippets/remote-big.css"))
        #expect(phone.exists(".note62/snippets/ok.css"))
    }

    @Test func aSnippetThatIsNotUTF8IsNeitherUploadedNorApplied() async throws {
        let server = InMemoryRemoteServer()
        let mac = try device("Mac", adapter: InMemorySyncAdapter(server: server))
        let phone = try device("Phone", adapter: InMemorySyncAdapter(server: server))
        defer { for device in [mac, phone] { try? FileManager.default.removeItem(at: device.root) } }
        let invalid = Data([0x61, 0x20, 0x7B, 0xFF, 0xFE, 0x7D])
        try FileManager.default.createDirectory(at: mac.url(".note62/snippets"), withIntermediateDirectories: true)
        try invalid.write(to: mac.url(".note62/snippets/latin1.css"))

        let report = try await mac.sync()
        #expect(report.skipped == [".note62/snippets/latin1.css"])
        #expect(report.uploaded.isEmpty)

        await server.put(".note62/snippets/remote-latin1.css", invalid)
        let received = try await phone.sync()
        #expect(received.skipped == [".note62/snippets/remote-latin1.css"])
        #expect(!phone.exists(".note62/snippets/remote-latin1.css"))
    }

    @Test func aSnippetThatIsASymbolicLinkIsLeftAlone() async throws {
        let server = InMemoryRemoteServer()
        let mac = try device("Mac", adapter: InMemorySyncAdapter(server: server))
        defer { try? FileManager.default.removeItem(at: mac.root) }
        let outside = FileManager.default.temporaryDirectory.appendingPathComponent("outside-\(UUID().uuidString).css")
        try Data("secret {}\n".utf8).write(to: outside)
        defer { try? FileManager.default.removeItem(at: outside) }
        try FileManager.default.createDirectory(at: mac.url(".note62/snippets"), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(
            at: mac.url(".note62/snippets/link.css"), withDestinationURL: outside)
        try mac.write(".note62/snippets/real.css", "real {}\n")

        let report = try await mac.sync()
        #expect(report.skipped == [".note62/snippets/link.css"])
        #expect(report.uploaded == [".note62/snippets/real.css"])
        #expect(await server.data(".note62/snippets/link.css") == nil)

        // A snippet that became a link later is not taken for deleted either.
        try mac.remove(".note62/snippets/real.css")
        try FileManager.default.createSymbolicLink(
            at: mac.url(".note62/snippets/real.css"), withDestinationURL: outside)
        let again = try await mac.sync()
        #expect(again.deletedRemote.isEmpty)
        #expect(await server.data(".note62/snippets/real.css") != nil)
    }

    // MARK: Safeguards

    @Test func aMassDeletionOfSnippetsIsHeldLikeOneOfNotes() async throws {
        let server = InMemoryRemoteServer()
        let mac = try device("Mac", adapter: InMemorySyncAdapter(server: server))
        defer { try? FileManager.default.removeItem(at: mac.root) }
        for index in 0..<12 { try mac.write(".note62/snippets/s\(index).css", "s\(index) {}\n") }
        try await mac.sync()

        try FileManager.default.removeItem(at: mac.url(".note62/snippets"))
        await #expect(throws: SyncError.self) { try await mac.sync() }
        #expect(await server.data(".note62/snippets/s0.css") != nil)
    }

    // MARK: Ignore rules

    @Test func aSnippetThatTheIgnoreRulesOfTheVaultExcludeIsNotSynchronized() async throws {
        let server = InMemoryRemoteServer()
        let mac = try device("Mac", adapter: InMemorySyncAdapter(server: server))
        defer { try? FileManager.default.removeItem(at: mac.root) }
        try mac.write(".note62/settings.json", "{\"ignore\": [\"private.css\"]}")
        try mac.write(".note62/snippets/private.css", "secret {}\n")
        try mac.write(".note62/snippets/shared.css", "shared {}\n")
        // The device syncs with a vault that opens with the rules above: a new one is opened after the settings.
        let store = VaultLocalStore(vault: try Vault.open(at: mac.root))
        let engine = SyncEngine(
            local: store, adapter: InMemorySyncAdapter(server: server), storage: InMemoryStateStorage(),
            options: SyncOptions(deviceName: "Mac"))
        let report = try await engine.sync()
        #expect(report.uploaded == [".note62/snippets/shared.css"])
        #expect(await server.data(".note62/snippets/private.css") == nil)
        #expect(store.isIgnored(".note62/snippets/private.css"))
        #expect(!store.isIgnored(".note62/snippets/shared.css"))
    }

    // MARK: Renames and the first run

    @Test func aRenameOfOnlyTheCaseOfASnippetIsApplied() async throws {
        let server = InMemoryRemoteServer()
        let mac = try device("Mac", adapter: InMemorySyncAdapter(server: server))
        let phone = try device("Phone", adapter: InMemorySyncAdapter(server: server))
        defer { for device in [mac, phone] { try? FileManager.default.removeItem(at: device.root) } }
        try mac.write(".note62/snippets/wide.css", "wide {}\n")
        try await mac.sync()
        try await phone.sync()

        try FileManager.default.moveItem(
            at: mac.url(".note62/snippets/wide.css"), to: mac.url(".note62/snippets/Wide-tmp.css"))
        try FileManager.default.moveItem(
            at: mac.url(".note62/snippets/Wide-tmp.css"), to: mac.url(".note62/snippets/Wide.css"))
        try await mac.sync()
        let report = try await phone.sync()
        #expect(report.collisions.isEmpty)
        let names = try FileManager.default.contentsOfDirectory(atPath: phone.url(".note62/snippets").path)
        #expect(names == ["Wide.css"], "\(names)")
    }

    @Test func aSnippetThatTheServerReplacesOnTheFirstRunIsKeptInTheHistory() async throws {
        let server = InMemoryRemoteServer()
        await server.put("Note.md", "on the server\n")
        let history = InMemorySyncHistory()
        let mac = try device(
            "Mac", adapter: InMemorySyncAdapter(server: server), history: history,
            options: { $0.firstSync = .useServer })
        defer { try? FileManager.default.removeItem(at: mac.root) }
        try mac.write("Mine.md", "mine\n")
        try mac.write(".note62/snippets/mine.css", "mine {}\n")

        let report = try await mac.sync()
        #expect(Set(report.trashedForServer) == ["Mine.md", ".note62/snippets/mine.css"])
        #expect(!mac.exists(".note62/snippets/mine.css"))
        let kept = await history.records.filter { $0.path == ".note62/snippets/mine.css" }
        #expect(kept.count == 1)
    }

    /// The failures are injected: the permissions of the user would not stop root (the user of the CI on Linux).
    @Test func aSnippetOrFolderThatCannotBeLookedAtMakesTheScanIncomplete() throws {
        let mac = try device("Mac", adapter: InMemorySyncAdapter(server: InMemoryRemoteServer()))
        defer { try? FileManager.default.removeItem(at: mac.root) }
        try mac.write(".note62/snippets/a.css", "a {}\n")
        try mac.write(".note62/snippets/b.css", "b {}\n")
        let metadata = mac.url(".note62").path
        let snippets = mac.url(".note62/snippets").path
        let fileA = mac.url(".note62/snippets/a.css").path

        func scan(failing path: String, with error: Int32) -> (files: [LocalFileInfo], unreadable: [String]) {
            SnippetPaths.scan(in: mac.root, statError: { $0 == path ? error : SnippetPaths.lookupError($0) })
        }
        // Nothing wrong: both are listed.
        #expect(SnippetPaths.scan(in: mac.root).files.map(\.path).count == 2)
        // A folder above the snippets that cannot be looked at is no missing folder.
        for folder in [metadata, snippets] {
            let result = scan(failing: folder, with: EACCES)
            #expect(result.files.isEmpty && !result.unreadable.isEmpty, "\(folder)")
        }
        // A file that cannot be looked at makes the scan incomplete; the other one is still listed.
        let one = scan(failing: fileA, with: EACCES)
        #expect(one.unreadable == [".note62/snippets/a.css"])
        #expect(one.files.map(\.path) == [".note62/snippets/b.css"])
        // What is really not there is an empty scan, also when a file vanished since the listing.
        let missing = scan(failing: metadata, with: ENOENT)
        #expect(missing.files.isEmpty && missing.unreadable.isEmpty)
        let vanished = scan(failing: fileA, with: ENOENT)
        #expect(vanished.unreadable.isEmpty && vanished.files.count == 1)
    }
}
