import Foundation
import Hummingbird
import HummingbirdTesting
import SyncKit
import Testing
import VaultKit

@testable import Note62dKit

/// Remembers which folders were listed (`PROPFIND` with `Depth: 1`), to count what a listing costs.
private final class ListedFolders: @unchecked Sendable {
    private let lock = NSLock()
    private var folders: [String] = []

    func add(_ folder: String) {
        lock.lock()
        folders.append(folder)
        lock.unlock()
    }

    /// The folders listed since the last call (sorted; the root is `""`).
    func take() -> [String] {
        lock.lock()
        defer { lock.unlock() }
        defer { folders = [] }
        return folders.sorted()
    }
}

/// Sends to one transport at a time, and to the next one after ``switchTo(_:)`` (a server that was started again).
private final class RestartableTransport: WebDAVTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var current: any WebDAVTransport
    private let listed: ListedFolders

    init(_ first: any WebDAVTransport, listed: ListedFolders) {
        current = first
        self.listed = listed
    }

    func switchTo(_ next: any WebDAVTransport) {
        lock.withLock { current = next }
    }

    func send(_ request: WebDAVRequest) async throws -> WebDAVResponse {
        let depth = request.headers.first { $0.key.lowercased() == "depth" }?.value
        if request.method == "PROPFIND", depth == "1" {
            let path = request.url.path.removingPercentEncoding ?? request.url.path
            let relative = path.hasPrefix("/dav/") ? String(path.dropFirst(5)) : ""
            listed.add(relative.hasSuffix("/") ? String(relative.dropLast()) : relative)
        }
        let transport = lock.withLock { current }
        return try await transport.send(request)
    }
}

/// The app's WebDAV adapter against the real server, in this process: a listing skips the folders that did not
/// change, and sees every change that was made anywhere in the tree.
struct FolderSkippingServerTests {
    private static let base = URL(string: "http://sync.example/dav/")!
    private static let tree = [
        "One/Two/Three/d.md", "One/Two/c.md", "One/b.md", "Other/Sub/f.md", "Other/e.md", "Third/g.md",
    ]
    /// Every folder of the tree and the vault itself.
    private static let allFolders = ["", ".note62", "One", "One/Two", "One/Two/Three", "Other", "Other/Sub", "Third"]

    private struct Setup {
        var adapter: WebDAVAdapter
        var listed: ListedFolders
        var transport: RestartableTransport
        var service: VaultService
        var profile: WebDAVServerProfile
    }

    /// An adapter that has probed the server and written the tree, with the vault followed (as the watcher does).
    private func start(
        _ env: Env, _ client: any TestClientProtocol, following: Bool = true, fill: Bool = true
    ) async throws -> Setup {
        let service = try #require(env.server.services.first)
        service.store.folderVersions.setFollowing(following)
        let listed = ListedFolders()
        let transport = RestartableTransport(InProcessTransport(client: client), listed: listed)
        let credentials = StaticCredentialProvider(.bearer(token: writeSecret))
        // The probe's clock stands still: it asks for three changes within a second, which a slow machine would not give.
        let profile = try await WebDAVAdapter.probe(
            baseURL: Self.base, credentials: credentials, transport: transport, sleep: { _ in },
            now: { Date(timeIntervalSince1970: 1_000_000) })
        let adapter = WebDAVAdapter(
            baseURL: Self.base, credentials: credentials, profile: profile, transport: transport, sleep: { _ in })
        if fill {
            for path in Self.tree {
                _ = try await adapter.write(path, data: Data(path.utf8), condition: .createOnly)
            }
        }
        return Setup(adapter: adapter, listed: listed, transport: transport, service: service, profile: profile)
    }

    /// The files of the vault in a listing; the shared ID of the vault (`.note62/vault-id.json`, which the server
    /// writes at the start) is no file of the tree.
    private func paths(_ listing: RemoteListing) -> [String] {
        listing.entries.map(\.path).filter { $0 != SyncedMetadata.vaultIDFile }.sorted()
    }

    private var expected: [String] { (Self.tree + ["Plán.md", "Ostatní.md"]).map { $0 }.sorted() }

    // MARK: Probe

    @Test func theProbeProvesDeepFolderVersionsWhileTheVaultIsFollowed() async throws {
        let env = try await Env()
        try await env.run { client in
            let setup = try await start(env, client, fill: false)
            #expect(setup.profile.folderETags && setup.profile.folderETagsDeep)
        }
    }

    @Test func theProbeProvesNothingWhileTheVaultIsNotFollowed() async throws {
        let env = try await Env()
        try await env.run { client in
            let setup = try await start(env, client, following: false, fill: false)
            #expect(!setup.profile.folderETagsDeep)
        }
    }

    // MARK: Skipping

    @Test func anUnchangedVaultIsListedByItsRootAlone() async throws {
        let env = try await Env()
        try await env.run { client in
            let setup = try await start(env, client)
            let first = try await setup.adapter.list(since: nil)
            _ = setup.listed.take()
            let second = try await setup.adapter.list(since: nil)
            #expect(second.entries == first.entries)
            #expect(setup.listed.take() == [""])
            #expect(paths(second).contains("One/Two/Three/d.md") && paths(second) == paths(first))
        }
    }

    @Test func aChangeDeepInsideListsOnlyTheFoldersOnTheWay() async throws {
        let env = try await Env()
        try await env.run { client in
            let setup = try await start(env, client)
            _ = try await setup.adapter.list(since: nil)
            let file = try #require(try await setup.adapter.stat("One/Two/Three/d.md"))
            _ = try await setup.adapter.write(
                "One/Two/Three/d.md", data: Data("changed".utf8), condition: .matches(version: file.version))
            _ = setup.listed.take()
            let listing = try await setup.adapter.list(since: nil)
            #expect(setup.listed.take() == ["", "One", "One/Two", "One/Two/Three"])
            #expect(listing.entries.first { $0.path == "One/Two/Three/d.md" }?.size == 7)
            #expect(paths(listing) == expected)
        }
    }

    @Test func aFileCreatedAndAFileDeletedBelowAreSeen() async throws {
        let env = try await Env()
        try await env.run { client in
            let setup = try await start(env, client)
            _ = try await setup.adapter.list(since: nil)
            _ = try await setup.adapter.write("Other/Sub/g.md", data: Data("g".utf8), condition: .createOnly)
            try await setup.adapter.delete("One/Two/c.md", ifVersion: nil)
            _ = setup.listed.take()
            let listing = try await setup.adapter.list(since: nil)
            #expect(setup.listed.take() == ["", "One", "One/Two", "Other", "Other/Sub"])
            #expect(paths(listing).contains("Other/Sub/g.md") && !paths(listing).contains("One/Two/c.md"))
            #expect(paths(listing).count == expected.count)
            // The listing after that, which reuses what the last one found, agrees with the server.
            let again = try await setup.adapter.list(since: nil)
            #expect(paths(again) == paths(listing))
            #expect(setup.listed.take().suffix(1) == [""])
        }
    }

    @Test func aFileMovedBetweenSubtreesIsSeenInBoth() async throws {
        let env = try await Env()
        try await env.run { client in
            let setup = try await start(env, client)
            _ = try await setup.adapter.list(since: nil)
            _ = try await setup.adapter.move(from: "One/Two/Three/d.md", to: "Other/Sub/d.md")
            _ = setup.listed.take()
            let listing = try await setup.adapter.list(since: nil)
            let listed = setup.listed.take()
            #expect(listed == ["", "One", "One/Two", "One/Two/Three", "Other", "Other/Sub"])
            #expect(paths(listing).contains("Other/Sub/d.md") && !paths(listing).contains("One/Two/Three/d.md"))
            #expect(paths(listing).count == expected.count)
        }
    }

    @Test func aFolderMovedAndOneDeletedAreSeen() async throws {
        let env = try await Env()
        try await env.run { client in
            let setup = try await start(env, client)
            _ = try await setup.adapter.list(since: nil)
            let moved = try await setup.transport.send(
                WebDAVRequest(
                    method: "MOVE", url: Self.base.appendingPathComponent("One/Two/"),
                    headers: [
                        "Destination": Self.base.appendingPathComponent("Third/Two/").absoluteString,
                        "Authorization": "Bearer \(writeSecret)",
                    ]))
            #expect((200..<300).contains(moved.status))
            try await setup.adapter.delete("Other", ifVersion: nil)
            let listing = try await setup.adapter.list(since: nil)
            let names = Set(paths(listing))
            let kept = ["Third/Two/Three/d.md", "Third/Two/c.md", "Third/g.md", "One/b.md", "Plán.md", "Ostatní.md"]
            #expect(names == Set(kept))
            // And what lies below the moved folder is not taken from the old place any more.
            let again = try await setup.adapter.list(since: nil)
            #expect(Set(paths(again)) == names)
        }
    }

    @Test func aFolderNeverHadIsListedWhenItAppears() async throws {
        let env = try await Env()
        try await env.run { client in
            let setup = try await start(env, client)
            _ = try await setup.adapter.list(since: nil)
            _ = try await setup.adapter.write("Fresh/Deep/x.md", data: Data("x".utf8), condition: .createOnly)
            _ = setup.listed.take()
            let listing = try await setup.adapter.list(since: nil)
            #expect(setup.listed.take() == ["", "Fresh", "Fresh/Deep"])
            #expect(paths(listing).contains("Fresh/Deep/x.md"))
        }
    }

    // MARK: Changes of others

    @Test func aChangeMadeOutsideTheServerIsSeenOnceTheWatcherReportsIt() async throws {
        let env = try await Env()
        try await env.run { client in
            let setup = try await start(env, client)
            _ = try await setup.adapter.list(since: nil)
            try Env.write(env.root, "One/Two/outside.md", "o")
            setup.service.store.recordExternalChange("One/Two/outside.md")
            _ = setup.listed.take()
            let listing = try await setup.adapter.list(since: nil)
            #expect(setup.listed.take() == ["", "One", "One/Two"])
            #expect(paths(listing).contains("One/Two/outside.md"))
        }
    }

    @Test func aFeedOfTheWatcherChangesTheVersionsAndTheEchoOfOurOwnWriteDoesNot() async throws {
        let env = try await Env()
        try await env.run { client in
            let setup = try await start(env, client)
            _ = try await setup.adapter.list(since: nil)
            let (input, continuation) = AsyncStream<[VaultChange]>.makeStream()
            var output = setup.service.changeFeed(of: input).makeAsyncIterator()
            func versions() async throws -> [String: String] {
                var result: [String: String] = [:]
                for path in Self.allFolders {
                    let entry = try await setup.service.store.lookup(path)
                    result[path] = try #require(entry).etag
                }
                return result
            }
            // Our own write: its echo (the watcher reports it a moment later) changes nothing more.
            let written = try await setup.adapter.write(
                "Other/Sub/own.md", data: Data("own".utf8), condition: .createOnly)
            let afterOwn = try await versions()
            continuation.yield([.changed("Other/Sub/own.md")])
            _ = await output.next()
            let afterEcho = try await versions()
            #expect(afterEcho == afterOwn, "the echo of \(written.path) changed a version")
            // Somebody else's write is not an echo.
            try Env.write(env.root, "Other/Sub/own.md", "someone else")
            continuation.yield([.changed("Other/Sub/own.md")])
            _ = await output.next()
            let afterOther = try await versions()
            #expect(afterOther["Other/Sub"] != afterEcho["Other/Sub"] && afterOther[""] != afterEcho[""])
            #expect(afterOther["One"] == afterEcho["One"])
            // A folder reported alone reaches everything below it; a lost event everything.
            continuation.yield([.subtreeChanged("One/Two")])
            _ = await output.next()
            let afterFolder = try await versions()
            #expect(afterFolder["One/Two/Three"] != afterOther["One/Two/Three"])
            #expect(afterFolder["Other"] == afterOther["Other"])
            continuation.yield([.rescan])
            _ = await output.next()
            let afterRescan = try await versions()
            #expect(Set(afterRescan.keys) == Set(afterFolder.keys))
            #expect(afterRescan.filter { afterFolder[$0.key] == $0.value }.isEmpty)
            continuation.finish()
        }
    }

    @Test func aWriteOfAnAgentMakesTheNextListingLookAtEverything() async throws {
        let env = try await Env()
        try await env.run { client in
            let setup = try await start(env, client)
            _ = try await setup.adapter.list(since: nil)
            let root = env.root
            try await setup.service.store.exclusively { try Env.write(root, "Third/agent.md", "a") }
            _ = setup.listed.take()
            let listing = try await setup.adapter.list(since: nil)
            #expect(setup.listed.take() == Self.allFolders)
            #expect(paths(listing).contains("Third/agent.md"))
        }
    }

    // MARK: Paths the watcher does not report

    @Test func aClientThatNeverAsksForChangesSeesAChangeInAnIgnoredPath() async throws {
        // `*.cache` is ignored by the vault: the watcher does not report it, the server serves it all the same.
        let env = try await Env(
            prepare: { configuration in
                let root = URL(fileURLWithPath: configuration.vaults[0].path)
                try Env.write(root, ".note62/settings.json", "{\"ignore\":[\"*.cache\"]}")
                try Env.write(root, "One/Two/state.cache", "one")
            })
        try await env.run { client in
            let setup = try await start(env, client)
            let first = try await setup.adapter.list(since: nil)
            let before = try #require(first.entries.first { $0.path == "One/Two/state.cache" })
            _ = setup.listed.take()
            // Rewritten by another program, deep inside a path nobody reported.
            try Env.write(env.root, "One/Two/state.cache", "a much longer content")
            let listing = try await setup.adapter.list(since: nil)
            let after = try #require(listing.entries.first { $0.path == "One/Two/state.cache" })
            #expect(after.size > before.size && after.version != before.version)
            #expect(setup.listed.take() == ["", "One", "One/Two"])
            // A file made in the ignored part, and one removed.
            try Env.write(env.root, "Other/Sub/new.cache", "n")
            try FileManager.default.removeItem(at: env.root.appendingPathComponent("One/Two/state.cache"))
            let later = paths(try await setup.adapter.list(since: nil))
            #expect(later.contains("Other/Sub/new.cache") && !later.contains("One/Two/state.cache"))
        }
    }

    // MARK: Encrypted transport

    @Test func anEncryptedTransportProvesDeepVersionsAndSkipsWhatDidNotChange() async throws {
        let setup = try await EncryptedEnv()
        let env = setup.env
        try await env.run { client in
            let service = try #require(env.server.services.first)
            service.store.folderVersions.setFollowing(true)
            let listed = ListedFolders()
            let transport = RestartableTransport(InProcessTransport(client: client), listed: listed)
            let credentials = StaticCredentialProvider(.bearer(token: writeSecret))
            let profile = try await WebDAVAdapter.probe(
                baseURL: Self.base, credentials: credentials, transport: transport, sleep: { _ in },
                now: { Date(timeIntervalSince1970: 1_000_000) })
            #expect(profile.folderETags && profile.folderETagsDeep)
            let remote = WebDAVAdapter(
                baseURL: Self.base, credentials: credentials, profile: profile, transport: transport, sleep: { _ in })
            let unlocked = try await VaultEncryption.unlock(
                remote, password: transportPassword, configuration: cheapEncryption)
            let adapter = unlocked.adapter
            for path in Self.tree {
                _ = try await adapter.write(path, data: Data(path.utf8), condition: .createOnly)
            }
            let first = try await adapter.list(since: nil)
            _ = listed.take()
            let second = try await adapter.list(since: nil)
            #expect(paths(second) == paths(first))
            #expect(listed.take().count == 1)
            // A change deep inside: the folders on the way are listed, no others, and it is not overlooked.
            let file = try #require(try await adapter.stat("One/Two/Three/d.md"))
            _ = try await adapter.write(
                "One/Two/Three/d.md", data: Data("changed".utf8), condition: .matches(version: file.version))
            _ = listed.take()
            let changed = try await adapter.list(since: nil)
            #expect(listed.take().count == 4)
            #expect(paths(changed) == paths(first))
            let read = try await adapter.read("One/Two/Three/d.md")
            #expect(read.data == Data("changed".utf8))
            // Another program's change is seen once reported.
            try Env.write(env.root, "Other/Sub/outside.md", "o")
            service.store.recordExternalChange("Other/Sub/outside.md")
            let outside = paths(try await adapter.list(since: nil))
            #expect(outside.contains("Other/Sub/outside.md"))
        }
    }

    // MARK: Restart

    @Test func aServerStartedAgainIsListedInFullOnceAndThenSkippedAgain() async throws {
        let env = try await Env()
        // The server is started again over the same folder: its numbers start again.
        let second = try NoteServer(
            configuration: Env.configuration(root: env.root, index: env.base.appendingPathComponent("index-2")),
            extraTools: [], log: { _ in })
        try await second.synchronize()
        try await env.run { first in
            try await second.makeApplication().test(.router) { next in
                let setup = try await start(env, first)
                _ = try await setup.adapter.list(since: nil)
                _ = try await setup.adapter.list(since: nil)
                // Folders the adapter saw, with the versions it saw them with, are not the ones of the new run.
                let service = try #require(second.services.first)
                service.store.folderVersions.setFollowing(true)
                setup.transport.switchTo(InProcessTransport(client: next))
                _ = setup.listed.take()
                let afterRestart = try await setup.adapter.list(since: nil)
                #expect(setup.listed.take() == Self.allFolders)
                #expect(paths(afterRestart) == expected)
                let again = try await setup.adapter.list(since: nil)
                #expect(setup.listed.take() == [""])
                #expect(paths(again) == expected)
            }
        }
    }
}
