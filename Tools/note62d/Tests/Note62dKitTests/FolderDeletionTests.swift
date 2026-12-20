import Foundation
import Hummingbird
import HummingbirdTesting
import SyncKit
import Testing

@testable import Note62dKit

/// The app asks the server to delete a folder only when it is empty (#1017): the server announces it can, so a slow
/// probe does not take that away, and it checks and deletes in one step (`rmdir`), whoever put the file there.
struct FolderDeletionTests {
    /// Runs `before` once for the first request that matches, then passes every request on.
    private final class Hook: WebDAVTransport, @unchecked Sendable {
        let base: InProcessTransport
        private let lock = NSLock()
        private var pending: (@Sendable (WebDAVRequest) async throws -> Void)?
        private var deletions: [WebDAVRequest] = []

        init(_ base: InProcessTransport) { self.base = base }

        func beforeFolderDeletion(_ body: @escaping @Sendable (WebDAVRequest) async throws -> Void) {
            lock.withLock { pending = body }
        }

        var folderDeletions: [WebDAVRequest] { lock.withLock { deletions } }

        func send(_ request: WebDAVRequest) async throws -> WebDAVResponse {
            if request.method == "DELETE", request.url.path.hasSuffix("Inbox") {
                let body = lock.withLock {
                    deletions.append(request)
                    defer { pending = nil }
                    return pending
                }
                try await body?(request)
            }
            return try await base.send(request)
        }
    }

    /// A probe that took several seconds by the client's clock: it proves nothing about the folder ETags.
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

    /// The adapter of the app after a probe too slow to prove anything about the folder ETags, and a second one for
    /// "another device".
    private struct Clients {
        let transport: Hook
        let adapter: WebDAVAdapter
        let other: WebDAVAdapter
    }

    private func adapters(_ client: any TestClientProtocol) async throws -> Clients {
        let url = try #require(URL(string: "http://sync.example/dav/"))
        let credentials = StaticCredentialProvider(.bearer(token: writeSecret))
        let transport = Hook(InProcessTransport(client: client))
        let clock = SlowClock()
        let profile = try await WebDAVAdapter.probe(
            baseURL: url, credentials: credentials, transport: transport, sleep: { _ in }, now: { clock.now() })
        #expect(!profile.folderETagsDeep)
        #expect(profile.deletesFoldersSafely)
        let adapter = WebDAVAdapter(baseURL: url, credentials: credentials, profile: profile, transport: transport)
        let other = WebDAVAdapter(
            baseURL: url, credentials: credentials, profile: profile, transport: InProcessTransport(client: client))
        return Clients(transport: transport, adapter: adapter, other: other)
    }

    @Test func aFileUploadedRightBeforeTheFolderDeletionStays() async throws {
        let env = try await Env()
        try await env.run { client in
            let clients = try await adapters(client)
            let (transport, adapter, other) = (clients.transport, clients.adapter, clients.other)
            try await adapter.createFolder("Inbox")
            transport.beforeFolderDeletion { _ in
                _ = try await other.write("Inbox/late.md", data: Data("late".utf8), condition: .createOnly)
            }

            await #expect(throws: SyncAdapterError.preconditionFailed("Inbox")) {
                try await adapter.deleteFolder("Inbox")
            }
            #expect(transport.folderDeletions.first?.headers["X-Note62-Delete-If-Empty"] == "1")
            let late = env.root.appendingPathComponent("Inbox/late.md")
            #expect(try Data(contentsOf: late) == Data("late".utf8))
            // Empty again: the folder goes.
            try await other.delete("Inbox/late.md", ifVersion: nil)
            #expect(try await adapter.deleteFolder("Inbox"))
            #expect(!FileManager.default.fileExists(atPath: env.root.appendingPathComponent("Inbox").path))
        }
    }

    /// A file another program writes into the vault folder on the server, which the server learns about only later.
    @Test func aFileWrittenOnTheServerDiskRightBeforeTheFolderDeletionStays() async throws {
        let env = try await Env()
        try await env.run { client in
            let clients = try await adapters(client)
            let (transport, adapter) = (clients.transport, clients.adapter)
            try await adapter.createFolder("Inbox")
            let disk = env.root.appendingPathComponent("Inbox/disk.md")
            transport.beforeFolderDeletion { _ in try Data("disk".utf8).write(to: disk) }

            await #expect(throws: SyncAdapterError.preconditionFailed("Inbox")) {
                try await adapter.deleteFolder("Inbox")
            }
            #expect(try Data(contentsOf: disk) == Data("disk".utf8))
        }
    }
}
