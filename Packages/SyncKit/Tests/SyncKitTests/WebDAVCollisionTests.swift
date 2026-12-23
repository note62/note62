import Foundation
import Testing

@testable import SyncKit

/// ETags made of size and seconds (Apache, Nextcloud): the same ETag for different content of the same size
/// written within one second. See ADR 0003, "racy" remote versions.
@Suite struct WebDAVCollisionTests {
    static let baseURL = WebDAVAdapterTests.baseURL

    private func makeAdapter(_ server: FakeWebDAVServer, clock: TestClock) async throws -> WebDAVAdapter {
        let profile = try await WebDAVAdapter.probe(
            baseURL: Self.baseURL, credentials: StaticCredentialProvider(nil), transport: server,
            sleep: { @Sendable seconds in clock.advance(by: seconds) })
        return WebDAVAdapter(
            baseURL: Self.baseURL, credentials: StaticCredentialProvider(nil), profile: profile, transport: server,
            sleep: WebDAVAdapterTests.noSleep)
    }

    // MARK: ETags made of size and seconds (Apache, Nextcloud)

    private static let collidingQuirks = FakeWebDAVServer.Quirks(sizeAndSecondETags: true)

    @Test func probeDetectsETagsMadeOfCoarseTime() async throws {
        let clock = TestClock()
        let coarse = FakeWebDAVServer(quirks: Self.collidingQuirks, clock: clock)
        let profile = try await WebDAVAdapter.probe(
            baseURL: Self.baseURL, credentials: StaticCredentialProvider(nil), transport: coarse,
            sleep: { clock.advance(by: $0) })
        #expect(profile.unreliableETags)
        #expect(profile.usableETags)  // they do change when the second changes
        let precise = FakeWebDAVServer(clock: clock)
        let reliable = try await WebDAVAdapter.probe(
            baseURL: Self.baseURL, credentials: StaticCredentialProvider(nil), transport: precise,
            sleep: { clock.advance(by: $0) })
        #expect(!reliable.unreliableETags)
    }

    @Test func freshFilesAreRacyOnlyOnAServerWithCoarseETags() async throws {
        let clock = TestClock()
        let coarse = FakeWebDAVServer(quirks: Self.collidingQuirks, clock: clock)
        let adapter = try await makeAdapter(coarse, clock: clock)
        let written = try await adapter.write("a.md", data: Data("1".utf8), condition: .createOnly)
        #expect(written.isRacy)
        #expect(try await adapter.stat("a.md")?.isRacy == true)
        #expect(try await adapter.read("a.md").info.isRacy)
        #expect(try await adapter.list(since: nil).entries.allSatisfy(\.isRacy))
        clock.advance(by: 3)
        #expect(try await adapter.stat("a.md")?.isRacy == false)
        #expect(try await adapter.read("a.md").info.isRacy == false)

        let precise = FakeWebDAVServer(clock: clock)
        let other = try await makeAdapter(precise, clock: clock)
        #expect(try await other.write("a.md", data: Data("1".utf8), condition: .createOnly).isRacy == false)
    }

    /// The collision itself: another client rewrites a file with different content of the same size within the
    /// second of our last write. The server's version does not change, only the content check finds out.
    @Test func sameSizeRewriteInTheSameSecondIsNotOverwrittenBlindly() async throws {
        let clock = TestClock()
        let server = FakeWebDAVServer(quirks: Self.collidingQuirks, clock: clock)
        let mac = TestDevice(
            "Mac", clock: clock, adapter: try await makeAdapter(server, clock: clock), hooks: AdapterHooks())
        let phone = TestDevice(
            "Phone", clock: clock, adapter: try await makeAdapter(server, clock: clock), hooks: AdapterHooks())
        await mac.local.put("a.md", "1111\n")
        try await mac.engine.sync()
        try await phone.engine.sync()
        #expect(await phone.local.text("a.md") == "1111\n")
        let before = await phone.storage.state?.entries["a.md"]
        #expect(before?.remoteRacy == true)

        // Another client writes the same number of bytes in the same second: the ETag stays the same.
        let versionBefore = try await etag(server, "a.md")
        try await put(server, "a.md", "2222\n")
        #expect(try await etag(server, "a.md") == versionBefore)

        // The phone has an own change, in the same second: a blind `If-Match` write would destroy "2222".
        await phone.local.put("a.md", "3333\n")
        let report = try await phone.engine.sync()
        let copy = try #require(report.conflicts.first?.copyPath)  // "2222" is saved, nothing is lost
        #expect(await phone.local.text(copy) == "2222\n")
        #expect(report.uploaded == [copy])  // the own change waits until the remote file is out of its time tick
        #expect(report.deferred == ["a.md"])
        #expect(server.fileData("a.md") == Data("2222\n".utf8))

        clock.advance(by: 3)
        let later = try await phone.engine.sync()
        #expect(later.uploaded == ["a.md"])
        #expect(server.fileData("a.md") == Data("3333\n".utf8))
        #expect(server.fileData(copy) == Data("2222\n".utf8))
        #expect(await phone.local.text("a.md") == "3333\n")
    }

    @Test func rewriteOfTheSameSizeIsDownloadedWhenTheLocalFileIsUnchanged() async throws {
        let clock = TestClock()
        let server = FakeWebDAVServer(quirks: Self.collidingQuirks, clock: clock)
        let mac = TestDevice(
            "Mac", clock: clock, adapter: try await makeAdapter(server, clock: clock), hooks: AdapterHooks())
        let phone = TestDevice(
            "Phone", clock: clock, adapter: try await makeAdapter(server, clock: clock), hooks: AdapterHooks())
        await mac.local.put("a.md", "1111\n")
        try await mac.engine.sync()
        try await phone.engine.sync()
        try await put(server, "a.md", "2222\n")  // same ETag as before
        let report = try await phone.engine.sync()
        #expect(report.downloaded == ["a.md"])
        #expect(await phone.local.text("a.md") == "2222\n")
    }

    /// The same while the local file is not downloaded (#1131): the content check still asks for the download.
    @Test func rewriteOfTheSameSizeAsksForTheDownloadOfAnEvictedFile() async throws {
        let clock = TestClock()
        let server = FakeWebDAVServer(quirks: Self.collidingQuirks, clock: clock)
        let mac = TestDevice(
            "Mac", clock: clock, adapter: try await makeAdapter(server, clock: clock), hooks: AdapterHooks())
        let phone = TestDevice(
            "Phone", clock: clock, adapter: try await makeAdapter(server, clock: clock), hooks: AdapterHooks())
        await mac.local.put("a.md", "1111\n")
        try await mac.engine.sync()
        try await phone.engine.sync()
        await phone.local.evict("a.md")

        #expect(try await phone.engine.sync().deferred.isEmpty)
        try await put(server, "a.md", "2222\n")  // same ETag as before
        #expect(try await phone.engine.sync().deferred == ["a.md"])
    }

    @Test func deleteAndRecreateInTheSameSecondIsSeenAsAChange() async throws {
        let clock = TestClock()
        let server = FakeWebDAVServer(quirks: Self.collidingQuirks, clock: clock)
        let phone = TestDevice(
            "Phone", clock: clock, adapter: try await makeAdapter(server, clock: clock), hooks: AdapterHooks())
        try await put(server, "a.md", "1111\n")
        try await phone.engine.sync()
        _ = try await server.send(
            WebDAVRequest(method: "DELETE", url: URL(string: Self.baseURL.absoluteString + "a.md")!))
        try await put(server, "a.md", "2222\n")
        // Local deletion by the user: it must not delete the remote file, which is a different one now.
        await phone.local.remove("a.md")
        let report = try await phone.engine.sync()
        #expect(report.deletedRemote.isEmpty)
        #expect(report.downloaded == ["a.md"])
        #expect(server.fileData("a.md") == Data("2222\n".utf8))
    }

    @Test func aServerThatRepeatsOurVersionForNewContentMarksThePathRacy() async throws {
        // The probe said the ETags are fine (a reliable profile), but the server hands out the same version for
        // the second write: the engine does not trust it any more and checks content next time.
        let clock = TestClock()
        let server = FakeWebDAVServer(quirks: Self.collidingQuirks, clock: clock)
        var reliable = WebDAVServerProfile()
        reliable.usableETags = true
        reliable.conditionalMatch = true
        reliable.conditionalCreate = true
        let adapter = WebDAVAdapter(
            baseURL: Self.baseURL, credentials: StaticCredentialProvider(nil), profile: reliable, transport: server,
            sleep: WebDAVAdapterTests.noSleep)
        let device = TestDevice("Mac", clock: clock, adapter: adapter, hooks: AdapterHooks())
        await device.local.put("a.md", "1111\n")
        try await device.engine.sync()
        #expect(await device.storage.state?.entries["a.md"]?.remoteRacy == false)
        await device.local.put("a.md", "2222\n")  // same second, same size: the server answers with the same version
        try await device.engine.sync()
        #expect(await device.storage.state?.entries["a.md"]?.remoteRacy == true)
    }

    @Test func racyFlagSurvivesTheStateFile() throws {
        let entry = SyncBaseEntry(
            hash: "h", size: 1, modified: 1, remoteVersion: "v", recordedAt: 2, remoteRacy: true)
        let decoded = try JSONDecoder().decode(SyncBaseEntry.self, from: JSONEncoder().encode(entry))
        #expect(decoded == entry)
        let old = Data(#"{"hash":"h","size":1,"modified":1,"remoteVersion":"v","recordedAt":2}"#.utf8)
        #expect(try JSONDecoder().decode(SyncBaseEntry.self, from: old).remoteRacy == false)
    }

    private func etag(_ server: FakeWebDAVServer, _ path: String) async throws -> String? {
        try await server.send(WebDAVRequest(method: "GET", url: URL(string: Self.baseURL.absoluteString + path)!))
            .headers["etag"]
    }

    private func put(_ server: FakeWebDAVServer, _ path: String, _ text: String) async throws {
        let response = try await server.send(
            WebDAVRequest(
                method: "PUT", url: URL(string: Self.baseURL.absoluteString + path)!, body: Data(text.utf8)))
        #expect((200..<300).contains(response.status))
    }
}
