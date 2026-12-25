import Foundation
import Testing

@testable import SyncKit

/// Answers of a server that look like a change although they are not one: an empty or short download, a name in
/// another Unicode form, a listed folder that answers "not found".
@Suite struct SyncServerAnswerTests {
    private final class Fault: @unchecked Sendable {
        /// `twin`: a listing shows the item whose encoded href ends with `folder` in the decomposed form as well.
        enum Value { case none, emptyGet, shortGet, folderGone, twin }
        private let lock = NSLock()
        private var value = Value.none
        private var folder = ""
        func set(_ new: Value, folder name: String = "") {
            lock.withLock { (value, folder) = (new, name) }
        }
        var current: (Value, String) { lock.withLock { (value, folder) } }
    }

    private struct Transport: WebDAVTransport {
        let server: FakeWebDAVServer
        let fault = Fault()

        func send(_ request: WebDAVRequest) async throws -> WebDAVResponse {
            var response = try await server.send(request)
            let (value, folder) = fault.current
            switch value {
            case .none: break
            case .emptyGet, .shortGet:
                if request.method == "GET", response.status == 200 {
                    response.body = value == .emptyGet ? Data() : response.body.prefix(3)
                }
            case .folderGone:
                if request.method == "PROPFIND", request.url.absoluteString.hasSuffix("/\(folder)/") {
                    response = WebDAVResponse(status: 404)
                }
            case .twin:
                if request.method == "PROPFIND" {
                    let lines = (String(bytes: response.body, encoding: .utf8) ?? "").split(separator: "\n")
                    let doubled = lines.flatMap { line -> [String] in
                        guard line.contains("\(folder)</D:href>") else { return [String(line)] }
                        return [String(line), line.replacingOccurrences(of: "Caf%C3%A9", with: "Cafe%CC%81")]
                    }
                    response.body = Data(doubled.joined(separator: "\n").utf8)
                }
            }
            return response
        }
    }

    private let clock = TestClock()
    private let server: FakeWebDAVServer
    private let transport: Transport

    init() {
        server = FakeWebDAVServer(clock: clock)
        transport = Transport(server: server)
    }

    private func adapter() async throws -> WebDAVAdapter {
        let profile = try await WebDAVAdapter.probe(
            baseURL: WebDAVAdapterTests.baseURL, credentials: StaticCredentialProvider(nil), transport: server,
            sleep: { @Sendable [clock] seconds in clock.advance(by: seconds) })
        return WebDAVAdapter(
            baseURL: WebDAVAdapterTests.baseURL, credentials: StaticCredentialProvider(nil), profile: profile,
            transport: transport, sleep: WebDAVAdapterTests.noSleep)
    }

    private func device() async throws -> TestDevice {
        TestDevice("Mac", clock: clock, adapter: try await adapter(), hooks: AdapterHooks())
    }

    // MARK: Downloads

    @Test(arguments: [false, true]) func aDownloadOfAnotherSizeWritesNothing(short: Bool) async throws {
        let mac = try await device()
        await mac.local.put("note.md", "long text\n")
        try await mac.sync()

        server.putSilently("note.md", Data("long text\nmore\n".utf8))
        transport.fault.set(short ? .shortGet : .emptyGet)
        let report = try await mac.sync()
        #expect(report.failed.map(\.path) == ["note.md"])
        #expect(report.downloaded == [])
        #expect(await mac.local.text("note.md") == "long text\n")

        transport.fault.set(.none)
        try await mac.sync()
        #expect(await mac.local.text("note.md") == "long text\nmore\n")
    }

    @Test func anEmptyDownloadInAConflictLeavesBothSidesAsTheyAre() async throws {
        let mac = try await device()
        await mac.local.put("note.md", "one\ntwo\n")
        try await mac.sync()

        server.putSilently("note.md", Data("one\ntwo\nserver\n".utf8))
        await mac.edit("note.md", "mine\ntwo\n")
        transport.fault.set(.emptyGet)
        let report = try await mac.sync()
        #expect(report.failed.map(\.path) == ["note.md"])
        #expect(await mac.local.text("note.md") == "mine\ntwo\n")
        #expect(server.fileData("note.md") == Data("one\ntwo\nserver\n".utf8))
        #expect(await mac.local.paths() == ["note.md"])
    }

    @Test func aFileRewrittenAfterTheListingIsStillDownloaded() async throws {
        let server = InMemoryRemoteServer()
        let mac = TestDevice("Mac", server: server, clock: clock)
        await server.put("note.md", "first\n")
        mac.hooks.setInterleave { operation, _ in
            if operation == "read" { await server.put("note.md", "second, longer\n") }
        }
        let report = try await mac.sync()
        #expect(report.failed.isEmpty)
        #expect(await mac.local.text("note.md") == "second, longer\n")
    }

    // MARK: Names in another Unicode form

    @Test func aFileNameInTheDecomposedFormIsNoDeletion() async throws {
        let mac = try await device()
        await mac.local.put("Caf\u{E9}.md", "text\n")
        try await mac.sync()

        server.removeSilently("Caf\u{E9}.md")
        server.putSilently("Cafe\u{301}.md", Data("text\n".utf8))
        let report = try await mac.sync()
        #expect(report.deletedLocal == [])
        #expect(report.uploaded == [])
        #expect(report.listingIssues.map(\.kind) == [.nameNotNFC])
        #expect(await mac.local.paths() == ["Caf\u{E9}.md"])
        // And on the run after it, which is given only what the state remembers.
        #expect(try await mac.sync().deletedLocal == [])
    }

    @Test func everythingBelowAFolderInTheDecomposedFormIsLeftAlone() async throws {
        let mac = try await device()
        for index in 1...12 { await mac.local.put("Caf\u{E9}/\(index).md", "text \(index)\n") }
        await mac.local.put("other.md", "x\n")
        try await mac.sync()

        let other = WebDAVAdapter(
            baseURL: WebDAVAdapterTests.baseURL, credentials: StaticCredentialProvider(nil),
            profile: WebDAVServerProfile(), transport: server)
        for index in 1...12 { server.removeSilently("Caf\u{E9}/\(index).md") }
        try await other.delete("Caf\u{E9}", ifVersion: nil)
        _ = try await server.send(
            WebDAVRequest(
                method: "MKCOL",
                url: try #require(URL(string: WebDAVAdapterTests.baseURL.absoluteString + "Cafe%CC%81/")),
                headers: [:], body: nil))
        server.putSilently("Cafe\u{301}/1.md", Data("text 1\n".utf8))

        let report = try await mac.sync()
        #expect(report.deletedLocal == [])
        #expect(report.foldersDeletedLocal == [])
        #expect(await mac.local.paths().count == 13)
    }

    @Test func aDeletionBesideAnotherNameIssueStillDeletes() async throws {
        let mac = try await device()
        await mac.local.put("a.md", "a\n")
        await mac.local.put("b.md", "b\n")
        try await mac.sync()

        server.removeSilently("a.md")
        server.putSilently("Cafe\u{301}.md", Data("text\n".utf8))
        let report = try await mac.sync()
        #expect(report.deletedLocal == ["a.md"])
        #expect(await mac.local.paths() == ["b.md"])
    }

    /// An incremental listing does not show the plain name beside the decomposed one again.
    @Test(arguments: [("Caf%C3%A9.md", "Caf\u{E9}.md"), ("Caf%C3%A9/", "Caf\u{E9}/a.md")])
    func aPlainNameBesideTheDecomposedOneStillSynchronizes(href: String, path: String) async throws {
        server.quirks.changesFeed = true
        let mac = try await device()
        await mac.local.put(path, "one\n")
        try await mac.sync()

        transport.fault.set(.twin, folder: href)
        server.restartChangeLog()
        try await mac.sync()
        await mac.edit(path, "two\n")
        #expect(try await mac.sync().uploaded == [path])
    }

    /// A decomposed name that appears later comes alone in the changes: the whole listing says what is beside it.
    @Test(arguments: [("Caf%C3%A9.md", "Caf\u{E9}.md"), ("Caf%C3%A9/", "Caf\u{E9}/a.md")])
    func aDecomposedNameThatAppearsLaterHidesNothing(href: String, path: String) async throws {
        server.quirks.changesFeed = true
        let mac = try await device()
        await mac.local.put(path, "one\n")
        // Twice: the second run reads the changes its own upload made.
        try await mac.sync()
        try await mac.sync()

        transport.fault.set(.twin, folder: href)
        server.logChange(href.hasSuffix("/") ? "Cafe\u{301}" : "Cafe\u{301}.md")
        try await mac.sync()
        await mac.edit(path, "two\n")
        #expect(try await mac.sync().uploaded == [path])
    }

    /// The marker of the folder is in the other form, the file below it is listed under its plain name.
    @Test func aListedFileBelowAMarkerInTheDecomposedFormStillSynchronizes() async throws {
        let bucket = FakeS3Server(configuration: FakeS3Server.configuration())
        let endpoint = try await S3Endpoint.fake(bucket)
        let mac = TestDevice("Mac", clock: clock, adapter: endpoint.adapter(), hooks: AdapterHooks())
        await mac.local.put("Caf\u{E9}/note.md", "one\n")
        try await mac.sync()

        bucket.remove("vault/Caf\u{E9}/")
        bucket.put("vault/Cafe\u{301}/", Data())
        try await mac.sync()
        await mac.edit("Caf\u{E9}/note.md", "two\n")
        #expect(try await mac.sync().uploaded == ["Caf\u{E9}/note.md"])
    }

    @Test func skippedFoldersDoNotCountAsRenamesOfDeletedOnes() async throws {
        let mac = try await device()
        for index in 1...10 {
            await mac.local.put("Caf\u{E9}/\(index)/a.md", "text \(index)\n")
            await mac.local.makeFolder("empty\(index)")
        }
        try await mac.sync()

        let other = WebDAVAdapter(
            baseURL: WebDAVAdapterTests.baseURL, credentials: StaticCredentialProvider(nil),
            profile: WebDAVServerProfile(), transport: server)
        for index in 1...10 {
            server.removeSilently("Caf\u{E9}/\(index)/a.md")
            try await other.delete("Caf\u{E9}/\(index)", ifVersion: nil)
            await mac.local.removeFolder("empty\(index)")
        }
        try await other.delete("Caf\u{E9}", ifVersion: nil)
        _ = try await server.send(
            WebDAVRequest(
                method: "MKCOL",
                url: try #require(URL(string: WebDAVAdapterTests.baseURL.absoluteString + "Cafe%CC%81/")),
                headers: [:], body: nil))

        await #expect(throws: SyncError.self) { try await mac.sync() }
    }

    @Test func aBadDownloadDuringMoveDetectionFailsOnlyThatPath() async throws {
        let mac = try await device()
        await mac.local.put("a.md", "long text\n")
        try await mac.sync()
        var state = try #require(await mac.storage.loadState())
        state.entries["a.md"]?.remoteRacy = true
        await mac.storage.saveState(state)

        await mac.local.remove("a.md")
        await mac.local.put("moved.md", "long text\n")
        transport.fault.set(.shortGet)
        let report = try await mac.sync()
        #expect(report.failed.map(\.path) == ["a.md"])
        #expect(report.uploaded == ["moved.md"])
    }

    // MARK: Listed folders that answer "not found"

    @Test func aListedFolderThatAnswersNotFoundStopsTheRun() async throws {
        let mac = try await device()
        await mac.local.put("work/a.md", "a\n")
        await mac.local.put("b.md", "b\n")
        try await mac.sync()

        transport.fault.set(.folderGone, folder: "work")
        await #expect(throws: SyncAdapterError.self) { try await mac.sync() }
        #expect(await mac.local.paths() == ["b.md", "work/a.md"])

        transport.fault.set(.none)
        for _ in 0..<2 { try await mac.sync() }
        #expect(await mac.local.paths() == ["b.md", "work/a.md"])
    }

    @Test func theSameInAnEncryptedVault() async throws {
        let created = try await VaultEncryption.create(
            on: try await adapter(), password: testPassword, configuration: fastEncryption)
        let mac = TestDevice("Mac", clock: clock, encrypted: created.adapter)
        await mac.local.put("work/a.md", "a\n")
        await mac.local.put("b.md", "b\n")
        try await mac.sync()

        let path = try #require(server.filePaths().first { $0.contains("/") })
        transport.fault.set(.folderGone, folder: String(path.prefix { $0 != "/" }))
        await #expect(throws: SyncAdapterError.self) { try await mac.sync() }
        #expect(await mac.local.paths() == ["b.md", "work/a.md"])
    }
}
