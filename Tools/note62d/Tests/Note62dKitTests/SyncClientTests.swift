import Foundation
import HTTPTypes
import Hummingbird
import HummingbirdTesting
import SyncKit
import Testing

@testable import Note62dKit

/// The WebDAV adapter of the app talking to the server, in this process: the requests go through the router of the
/// server without a socket.
struct InProcessTransport: WebDAVTransport {
    let client: any TestClientProtocol

    func send(_ request: WebDAVRequest) async throws -> WebDAVResponse {
        var fields = HTTPFields()
        for (name, value) in request.headers {
            if let field = HTTPField.Name(name) { fields[field] = value }
        }
        let components = URLComponents(url: request.url, resolvingAgainstBaseURL: false)
        let uri = (components?.percentEncodedPath ?? "/") + (components?.percentEncodedQuery.map { "?" + $0 } ?? "")
        guard let method = HTTPRequest.Method(request.method) else { throw SyncAdapterError.network("method") }
        return try await client.execute(
            uri: uri, method: method, headers: fields, body: request.body.map { ByteBuffer(bytes: $0) }
        ) { response in
            var headers: [String: String] = [:]
            for field in response.headers { headers[field.name.rawName.lowercased()] = field.value }
            return WebDAVResponse(
                status: Int(response.status.code), headers: headers, body: Data(response.body.readableBytesView))
        }
    }
}

struct SyncClientTests {
    private func adapter(
        _ client: any TestClientProtocol, secret: String = writeSecret, base: String = "http://sync.example/dav/"
    ) async throws -> WebDAVAdapter {
        let transport = InProcessTransport(client: client)
        let credentials = StaticCredentialProvider(.bearer(token: secret))
        let url = try #require(URL(string: base))
        let profile = try await WebDAVAdapter.probe(
            baseURL: url, credentials: credentials, transport: transport, sleep: { _ in })
        return WebDAVAdapter(baseURL: url, credentials: credentials, profile: profile, transport: transport)
    }

    @Test func theAppRecognisesTheServerAndItsProtection() async throws {
        let env = try await Env()
        try await env.run { client in
            let transport = InProcessTransport(client: client)
            let url = try #require(URL(string: "http://sync.example/dav/"))
            let profile = try await WebDAVAdapter.probe(
                baseURL: url, credentials: StaticCredentialProvider(.basic(user: "me", password: writeSecret)),
                transport: transport, sleep: { _ in })
            #expect(profile.note62d?.features == ["changes", "notify", "delete-if-empty"])
            #expect(profile.note62d?.version == NoteServer.version)
            #expect(profile.usableETags)
            #expect(profile.conditionalMatch)
            #expect(profile.conditionalCreate)
            #expect(!profile.unreliableETags)
            #expect(profile.protectsConcurrentWrites)
            // The probe cleans up after itself.
            let left = try FileManager.default.contentsOfDirectory(atPath: env.root.path)
            #expect(!left.contains { $0.hasPrefix(".note62-probe") })
        }
    }

    @Test func listReadWriteMoveAndDeleteThroughTheAdapter() async throws {
        let env = try await Env()
        try await env.run { client in
            let adapter = try await adapter(client)
            let listing = try await adapter.list(since: nil)
            let names = Set(listing.entries.map { $0.path.precomposedStringWithCanonicalMapping })
            // The notes and the shared ID of the vault, which the server wrote at the start.
            #expect(names == ["Plán.md", "Ostatní.md", SyncedMetadata.vaultIDFile], "\(listing.entries.map(\.path))")

            let created = try await adapter.write(
                "Složka/Nová poznámka #1.md", data: Data("# Nová\n".utf8), condition: .createOnly)
            #expect(created.size == Int64("# Nová\n".utf8.count))
            let read = try await adapter.read("Složka/Nová poznámka #1.md")
            #expect(read.data == Data("# Nová\n".utf8))
            #expect(read.info.version == created.version)

            // Writing over a version that is gone is refused and the file stays.
            await #expect(throws: SyncAdapterError.self) {
                try await adapter.write(
                    "Složka/Nová poznámka #1.md", data: Data("x".utf8), condition: .matches(version: "\"stale\""))
            }
            await #expect(throws: SyncAdapterError.self) {
                try await adapter.write("Složka/Nová poznámka #1.md", data: Data("x".utf8), condition: .createOnly)
            }
            let updated = try await adapter.write(
                "Složka/Nová poznámka #1.md", data: Data("# Nová 2\n".utf8),
                condition: .matches(version: created.version))
            #expect(updated.version != created.version)

            let moved = try await adapter.move(from: "Složka/Nová poznámka #1.md", to: "Jiná/Přejmenovaná.md")
            #expect(moved.size == Int64("# Nová 2\n".utf8.count))
            #expect(try await adapter.stat("Složka/Nová poznámka #1.md") == nil)
            await #expect(throws: SyncAdapterError.self) {
                try await adapter.move(from: "Plán.md", to: "Jiná/Přejmenovaná.md")
            }

            try await adapter.delete("Jiná/Přejmenovaná.md", ifVersion: moved.version)
            #expect(try await adapter.stat("Jiná/Přejmenovaná.md") == nil)
            try await adapter.delete("Jiná/Přejmenovaná.md", ifVersion: nil)  // already gone is fine
            #expect(try await adapter.list(since: nil).entries.count == 3)
        }
    }

    @Test func aWrongTokenIsUnauthorizedForTheApp() async throws {
        let env = try await Env()
        try await env.run { client in
            let transport = InProcessTransport(client: client)
            let url = try #require(URL(string: "http://sync.example/dav/"))
            await #expect(throws: SyncAdapterError.self) {
                try await WebDAVAdapter.probe(
                    baseURL: url,
                    credentials: StaticCredentialProvider(.bearer(token: "wrong-secret-0123456789abcdef")),
                    transport: transport, sleep: { _ in })
            }
        }
    }

    @Test func aFileOverTheLimitIsAClearErrorInTheApp() async throws {
        let env = try await Env { $0.maxRequestBytes = 4096 }
        try await env.run { client in
            let adapter = try await adapter(client)
            await #expect(throws: SyncAdapterError.tooLarge("big.bin")) {
                try await adapter.write("big.bin", data: Data(count: 10_000), condition: .createOnly)
            }
        }
    }
}
