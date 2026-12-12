import Foundation
import Testing

@testable import SyncKit

/// The adapter and the engine against a server that offers the changes since a cursor (`note62d`): only what
/// changed is looked at, and nothing is lost when the cursor is refused, the server forgot its log or a run fails.
@Suite struct Note62dChangesTests {
    private static let baseURL = URL(string: "http://fake.test/dav/vault/")!

    private func adapter(_ server: FakeWebDAVServer) async throws -> WebDAVAdapter {
        let credentials = StaticCredentialProvider(nil)
        let profile = try await WebDAVAdapter.probe(
            baseURL: Self.baseURL, credentials: credentials, transport: server, sleep: { _ in })
        return WebDAVAdapter(
            baseURL: Self.baseURL, credentials: credentials, profile: profile, transport: server, sleep: { _ in })
    }

    private func devices(_ server: FakeWebDAVServer) async throws -> (mac: TestDevice, other: WebDAVAdapter) {
        let hooks = AdapterHooks()
        let mac = TestDevice("Mac", clock: TestClock(), adapter: try await adapter(server), hooks: hooks)
        return (mac, try await adapter(server))
    }

    @Test func theProbeReadsTheFeaturesAndTheAdapterUsesTheCursor() async throws {
        let server = FakeWebDAVServer(quirks: .init(changesFeed: true))
        let adapter = try await adapter(server)
        #expect(adapter.capabilities.contains(.changeToken))
        #expect(adapter.profile.note62d?.supports("notify") == true)
        let first = try await adapter.list(since: nil)
        #expect(first.isComplete && first.token != nil)
        let plain = try await self.adapter(FakeWebDAVServer())
        #expect(!plain.capabilities.contains(.changeToken))
    }

    @Test func aChangeOnTheServerComesWithoutListingTheVault() async throws {
        let server = FakeWebDAVServer(quirks: .init(changesFeed: true))
        let (mac, other) = try await devices(server)
        _ = try await other.write("Notes/a.md", data: Data("a".utf8), condition: .createOnly)
        _ = try await other.write("b.md", data: Data("b".utf8), condition: .createOnly)
        try await mac.sync()
        #expect(await mac.local.text("Notes/a.md") == "a")

        let listingsBefore = server.depthOneRequests()
        _ = try await other.write("Notes/c.md", data: Data("c".utf8), condition: .createOnly)
        let report = try await mac.sync()
        #expect(report.downloaded == ["Notes/c.md"])
        #expect(await mac.local.text("Notes/c.md") == "c")
        // Looked at the one path the server named, not at any folder.
        #expect(server.depthOneRequests() == listingsBefore)
    }

    @Test func rewritesAndDeletionsComeThroughTheCursorToo() async throws {
        let server = FakeWebDAVServer(quirks: .init(changesFeed: true))
        let (mac, other) = try await devices(server)
        _ = try await other.write("a.md", data: Data("one".utf8), condition: .createOnly)
        _ = try await other.write("Folder/b.md", data: Data("b".utf8), condition: .createOnly)
        try await mac.sync()
        let a = try #require(try await other.stat("a.md"))
        _ = try await other.write("a.md", data: Data("two!".utf8), condition: .matches(version: a.version))
        try await other.delete("Folder/b.md", ifVersion: nil)
        let report = try await mac.sync()
        #expect(report.downloaded == ["a.md"])
        #expect(report.deletedLocal == ["Folder/b.md"])
        #expect(await mac.local.text("a.md") == "two!")
    }

    @Test func aDeletedFolderDeletesEverythingKnownBelowIt() async throws {
        let server = FakeWebDAVServer(quirks: .init(changesFeed: true))
        let (mac, other) = try await devices(server)
        _ = try await other.write("Old/a.md", data: Data("a".utf8), condition: .createOnly)
        _ = try await other.write("Old/Deep/b.md", data: Data("b".utf8), condition: .createOnly)
        _ = try await other.write("keep.md", data: Data("k".utf8), condition: .createOnly)
        try await mac.sync()
        // The server reports the folder, not its files (as it does when a folder is moved or deleted).
        let delete = WebDAVRequest(method: "DELETE", url: Self.baseURL.appendingPathComponent("Old/"))
        _ = try await server.send(delete)
        let report = try await mac.sync()
        #expect(Set(report.deletedLocal) == ["Old/a.md", "Old/Deep/b.md"])
        #expect(await mac.local.text("keep.md") == "k")
    }

    @Test func aFolderThatChangedIsListedInFullSoWhatLeftItIsGone() async throws {
        let server = FakeWebDAVServer(quirks: .init(changesFeed: true))
        let (mac, other) = try await devices(server)
        _ = try await other.write("Dir/a.md", data: Data("a".utf8), condition: .createOnly)
        _ = try await other.write("Dir/b.md", data: Data("b".utf8), condition: .createOnly)
        try await mac.sync()
        // A change nobody told the log about, and the log only says the folder changed.
        server.removeSilently("Dir/b.md")
        server.putSilently("Dir/c.md", Data("c".utf8))
        server.logChange("Dir")
        let report = try await mac.sync()
        #expect(report.deletedLocal == ["Dir/b.md"])
        #expect(report.downloaded == ["Dir/c.md"])
    }

    @Test func anAnswerAboutAnotherSpellingOfThePathIsNotTrusted() async throws {
        let server = FakeWebDAVServer(quirks: .init(changesFeed: true, foldsCase: true))
        let (mac, other) = try await devices(server)
        _ = try await other.write("Notes/A.md", data: Data("a".utf8), condition: .createOnly)
        try await mac.sync()
        let listingsBefore = server.depthOneRequests()
        // The log names the path in a spelling the server answers for with the file of another one.
        server.putSilently("Notes/B.md", Data("b".utf8))
        server.logChange("notes/a.md")
        let report = try await mac.sync()
        // Not taken for the state of "notes/a.md": everything was listed, so the file nobody told the log about came.
        #expect(server.depthOneRequests() > listingsBefore)
        #expect(report.downloaded == ["Notes/B.md"])
    }

    @Test func aServerThatForgotItsLogListsEverything() async throws {
        let server = FakeWebDAVServer(quirks: .init(changesFeed: true))
        let (mac, other) = try await devices(server)
        _ = try await other.write("a.md", data: Data("a".utf8), condition: .createOnly)
        try await mac.sync()
        // A restart: the log is gone, and the file written meanwhile is in no log.
        server.restartChangeLog()
        server.putSilently("new.md", Data("n".utf8))
        let report = try await mac.sync()
        #expect(report.downloaded == ["new.md"])
        // The new cursor works: the next run is incremental again.
        let before = server.depthOneRequests()
        _ = try await other.write("later.md", data: Data("l".utf8), condition: .createOnly)
        #expect(try await mac.sync().downloaded == ["later.md"])
        #expect(server.depthOneRequests() == before)
    }

    @Test func aCursorTheServerRefusesListsEverything() async throws {
        let server = FakeWebDAVServer(quirks: .init(changesFeed: true))
        let adapter = try await adapter(server)
        _ = try await adapter.write("a.md", data: Data("a".utf8), condition: .createOnly)
        let listing = try await adapter.list(since: "not-a-cursor")
        #expect(listing.isComplete)
        #expect(listing.entries.map(\.path) == ["a.md"])
        #expect(listing.token != nil)
    }

    @Test func aServerWithoutTheEndpointStillListsEverythingEveryTime() async throws {
        // The probe saw the headers, but a proxy in the way does not pass the extension address.
        var profile = WebDAVServerProfile()
        profile.note62d = Note62dInfo(version: "1", features: ["changes"])
        let server = FakeWebDAVServer()
        let adapter = WebDAVAdapter(
            baseURL: Self.baseURL, credentials: StaticCredentialProvider(nil), profile: profile, transport: server)
        _ = try await adapter.write("a.md", data: Data("a".utf8), condition: .createOnly)
        let listing = try await adapter.list(since: "1:1")
        #expect(listing.isComplete && listing.token == nil)
        #expect(listing.entries.map(\.path) == ["a.md"])
    }

    @Test func aFailedRunDoesNotMoveTheCursorSoNothingIsLost() async throws {
        let server = FakeWebDAVServer(quirks: .init(changesFeed: true))
        let (mac, other) = try await devices(server)
        _ = try await other.write("a.md", data: Data("a".utf8), condition: .createOnly)
        try await mac.sync()
        _ = try await other.write("b.md", data: Data("b".utf8), condition: .createOnly)
        // The connection fails while the file is fetched.
        server.failBefore = { $0.method == "GET" && $0.url.path.hasSuffix("b.md") }
        await #expect(throws: SyncAdapterError.self) { try await mac.sync() }
        #expect(await mac.local.text("b.md") == nil)
        server.failBefore = nil
        #expect(try await mac.sync().downloaded == ["b.md"])
    }

    @Test func changesMadeWhileTheRunWasListingShowUpInTheNextRun() async throws {
        let server = FakeWebDAVServer(quirks: .init(changesFeed: true))
        let (mac, other) = try await devices(server)
        _ = try await other.write("a.md", data: Data("a".utf8), condition: .createOnly)
        try await mac.sync()
        // The cursor is taken before a full listing: a file written right after it is in both the listing and the
        // next answer, which is harmless; one that was written before it is never missed.
        server.restartChangeLog()
        _ = try await other.write("b.md", data: Data("b".utf8), condition: .createOnly)
        #expect(try await mac.sync().downloaded == ["b.md"])
        #expect(try await mac.sync().downloaded.isEmpty)
    }

    @Test func aPathThatIsNotAPlainRelativeOneMakesTheRunListEverything() async throws {
        let server = FakeWebDAVServer(quirks: .init(changesFeed: true))
        let adapter = try await adapter(server)
        _ = try await adapter.write("a.md", data: Data("a".utf8), condition: .createOnly)
        let cursor = try #require(try await adapter.list(since: nil).token)
        server.logChange("../etc/passwd")
        let listing = try await adapter.list(since: cursor)
        #expect(listing.isComplete)
        #expect(listing.entries.map(\.path) == ["a.md"])
    }

    @Test func aNameInAnotherNormalizationIsNeverTakenForADeletion() async throws {
        let server = FakeWebDAVServer(quirks: .init(changesFeed: true))
        let adapter = try await adapter(server)
        let cursor = try #require(try await adapter.list(since: nil).token)
        let nfd = "Ra\u{0302}d.md"  // not in NFC
        server.logChange(nfd)
        let listing = try await adapter.list(since: cursor)
        #expect(!listing.isComplete)
        #expect(listing.deleted.isEmpty && listing.entries.isEmpty)
        #expect(await adapter.listingIssues().count == 1)
    }

    @Test func manyDeletionsLookLikeAFailureAndNeedConfirmation() async throws {
        let server = FakeWebDAVServer(quirks: .init(changesFeed: true))
        let (mac, other) = try await devices(server)
        for index in 0..<12 { _ = try await other.write("n\(index).md", data: Data("x".utf8), condition: .createOnly) }
        try await mac.sync()
        for index in 0..<12 { try await other.delete("n\(index).md", ifVersion: nil) }
        await #expect(throws: SyncError.self) { try await mac.sync() }
        #expect(await mac.local.text("n0.md") == "x")
    }
}
