import Foundation
import Testing

@testable import SyncKit

/// Folders whose ETag did not change are not listed again, but only on a server that proved (probe) that the ETag of
/// a folder follows every change below it.
@Suite struct FolderSkippingTests {
    private static let baseURL = URL(string: "http://fake.test/dav/vault/")!

    private func adapter(_ server: FakeWebDAVServer) async throws -> WebDAVAdapter {
        let credentials = StaticCredentialProvider(nil)
        let profile = try await WebDAVAdapter.probe(
            baseURL: Self.baseURL, credentials: credentials, transport: server, sleep: { _ in },
            now: { Date(timeIntervalSince1970: 1_000_000) })
        return WebDAVAdapter(
            baseURL: Self.baseURL, credentials: credentials, profile: profile, transport: server, sleep: { _ in })
    }

    private func fill(_ adapter: WebDAVAdapter) async throws {
        for path in ["a.md", "One/b.md", "One/Two/c.md", "One/Two/Three/d.md", "Other/e.md", "Other/Sub/f.md"] {
            _ = try await adapter.write(path, data: Data(path.utf8), condition: .createOnly)
        }
    }

    // MARK: Probe

    @Test func theProbeProvesFolderETagsThatFollowEveryChangeBelow() async throws {
        let profile = try await adapter(FakeWebDAVServer(quirks: .init(folderETags: true))).profile
        #expect(profile.folderETags && profile.folderETagsDeep)
        #expect(profile.capabilities.contains(.folderVersions))
    }

    @Test func aServerWhoseFolderETagsIgnoreTheSubfoldersIsNotTrusted() async throws {
        let profile = try await adapter(FakeWebDAVServer(quirks: .init(folderETags: true, shallowFolderETags: true)))
            .profile
        #expect(profile.folderETags)  // it changes for what lies directly inside
        #expect(!profile.folderETagsDeep)
        #expect(!profile.capabilities.contains(.folderVersions))
    }

    @Test func changesSpreadOverMoreThanASecondProveNothing() async throws {
        // An ETag made of a time in seconds would follow changes that are that far apart as well.
        let ticks = LockedCounter()
        let profile = try await WebDAVAdapter.probe(
            baseURL: Self.baseURL, credentials: StaticCredentialProvider(nil),
            transport: FakeWebDAVServer(quirks: .init(folderETags: true)), sleep: { _ in },
            now: { Date(timeIntervalSince1970: 1_000_000 + Double(ticks.next())) })
        #expect(profile.folderETags)
        #expect(!profile.folderETagsDeep)
    }

    @Test func aServerWithoutFolderETagsIsNotTrusted() async throws {
        let profile = try await adapter(FakeWebDAVServer()).profile
        #expect(!profile.folderETags && !profile.folderETagsDeep)
    }

    @Test func aProfileSavedBeforeTheCheckStillReadsAndSkipsNothing() throws {
        let old = """
            {"usableETags":true,"conditionalMatch":true,"conditionalCreate":true,"unreliableETags":false,\
            "folderETags":true,"depthInfinity":false,"davHeader":"1"}
            """
        let profile = try JSONDecoder().decode(WebDAVServerProfile.self, from: Data(old.utf8))
        #expect(profile.folderETags && !profile.folderETagsDeep)
        let again = try JSONDecoder().decode(WebDAVServerProfile.self, from: try JSONEncoder().encode(profile))
        #expect(again == profile)
    }

    // MARK: Listing

    @Test func anUnchangedVaultIsListedByItsRootFolderAlone() async throws {
        let server = FakeWebDAVServer(quirks: .init(folderETags: true))
        let adapter = try await adapter(server)
        try await fill(adapter)
        let first = try await adapter.list(since: nil)
        #expect(first.entries.count == 6)
        let before = server.depthOneRequests()
        let second = try await adapter.list(since: nil)
        #expect(second.entries == first.entries)
        #expect(server.depthOneRequests() - before == 1)
    }

    @Test func aChangeDeepInsideListsOnlyTheFoldersOnTheWay() async throws {
        let server = FakeWebDAVServer(quirks: .init(folderETags: true))
        let adapter = try await adapter(server)
        try await fill(adapter)
        _ = try await adapter.list(since: nil)
        let file = try #require(try await adapter.stat("One/Two/Three/d.md"))
        _ = try await adapter.write(
            "One/Two/Three/d.md", data: Data("changed".utf8), condition: .matches(version: file.version))
        let before = server.depthOneRequests()
        let listing = try await adapter.list(since: nil)
        // The root, One, Two and Three: not Other and its subfolder.
        #expect(server.depthOneRequests() - before == 4)
        #expect(listing.entries.first { $0.path == "One/Two/Three/d.md" }?.size == 7)
        #expect(listing.entries.count == 6)
    }

    @Test func aFileAddedAndAFileDeletedBelowAreSeen() async throws {
        let server = FakeWebDAVServer(quirks: .init(folderETags: true))
        let adapter = try await adapter(server)
        try await fill(adapter)
        _ = try await adapter.list(since: nil)
        _ = try await adapter.write("Other/Sub/g.md", data: Data("g".utf8), condition: .createOnly)
        try await adapter.delete("One/Two/c.md", ifVersion: nil)
        let paths = try await adapter.list(since: nil).entries.map(\.path)
        #expect(paths.contains("Other/Sub/g.md"))
        #expect(!paths.contains("One/Two/c.md"))
        #expect(paths.count == 6)
        // And the one after that, which reuses what the last one found, still agrees with the server.
        #expect(try await adapter.list(since: nil).entries.map(\.path) == paths)
    }

    @Test func aFolderThatIsGoneAndOneThatIsNewAreSeen() async throws {
        let server = FakeWebDAVServer(quirks: .init(folderETags: true))
        let adapter = try await adapter(server)
        try await fill(adapter)
        _ = try await adapter.list(since: nil)
        _ = try await server.send(WebDAVRequest(method: "DELETE", url: Self.baseURL.appendingPathComponent("Other/")))
        _ = try await adapter.write("Fresh/x.md", data: Data("x".utf8), condition: .createOnly)
        let paths = Set(try await adapter.list(since: nil).entries.map(\.path))
        #expect(paths == ["a.md", "One/b.md", "One/Two/c.md", "One/Two/Three/d.md", "Fresh/x.md"])
    }

    @Test func aServerWithShallowFolderETagsIsListedInFullEveryTime() async throws {
        let server = FakeWebDAVServer(quirks: .init(folderETags: true, shallowFolderETags: true))
        let adapter = try await adapter(server)
        try await fill(adapter)
        let first = try await adapter.list(since: nil)
        let before = server.depthOneRequests()
        let file = try #require(try await adapter.stat("One/Two/Three/d.md"))
        _ = try await adapter.write(
            "One/Two/Three/d.md", data: Data("changed".utf8), condition: .matches(version: file.version))
        let second = try await adapter.list(since: nil)
        #expect(server.depthOneRequests() - before == 6)  // every folder: the root and five below it
        #expect(second.entries.first { $0.path == "One/Two/Three/d.md" }?.size == 7)
        #expect(second.entries.count == first.entries.count)
    }

    @Test func aServerWithoutFolderETagsIsListedInFullEveryTime() async throws {
        let server = FakeWebDAVServer()
        let adapter = try await adapter(server)
        try await fill(adapter)
        _ = try await adapter.list(since: nil)
        let before = server.depthOneRequests()
        _ = try await adapter.list(since: nil)
        #expect(server.depthOneRequests() - before == 6)
    }

    @Test func everyTenthListingLooksAtEverything() async throws {
        let server = FakeWebDAVServer(quirks: .init(folderETags: true))
        let adapter = try await adapter(server)
        try await fill(adapter)
        _ = try await adapter.list(since: nil)
        // Something the folder ETags cannot show, like a server that hides one change in a folder from its ETag.
        server.putSilentlyKeepingFolderETags("One/Two/hidden.md", Data("h".utf8))
        var found = false
        for _ in 0..<WebDAVAdapter.fullListingEvery + 1 {
            found = try await adapter.list(since: nil).entries.contains { $0.path == "One/Two/hidden.md" }
            if found { break }
        }
        #expect(found)
    }

    @Test func aFileThatMayStillChangeWithoutANewETagKeepsItsFoldersListed() async throws {
        let server = FakeWebDAVServer(quirks: .init(folderETags: true, weakETagsForFreshFiles: true))
        let adapter = try await adapter(server)
        _ = try await adapter.write("Dir/fresh.md", data: Data("1".utf8), condition: .createOnly)
        let first = try await adapter.list(since: nil)
        #expect(first.entries.first?.isRacy == true)
        let before = server.depthOneRequests()
        _ = try await adapter.list(since: nil)
        #expect(server.depthOneRequests() - before == 2)  // Dir was not skipped
    }

    @Test func namesThatCollideAreNeverSkippedOver() async throws {
        let server = FakeWebDAVServer(quirks: .init(folderETags: true))
        let adapter = try await adapter(server)
        try await fill(adapter)
        server.putSilently("One/Rad.md", Data("1".utf8))
        server.putSilently("One/Ra\u{0302}d.md", Data("2".utf8))
        _ = try await adapter.list(since: nil)
        #expect(await adapter.listingIssues().isEmpty == false)
        let before = server.depthOneRequests()
        _ = try await adapter.list(since: nil)
        #expect(server.depthOneRequests() - before == 6)
        #expect(await adapter.listingIssues().isEmpty == false)
    }
}

/// Counts the reads of a clock in a test.
private final class LockedCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0
    func next() -> Int {
        lock.withLock {
            value += 1
            return value
        }
    }
}
