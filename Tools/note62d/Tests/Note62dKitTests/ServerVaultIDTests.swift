import Foundation
import HTTPTypes
import Hummingbird
import HummingbirdTesting
import SyncKit
import Testing
import VaultKit

@testable import Note62dKit

/// The shared ID of the vault (#1008, docs/13): the server takes it from `.note62/vault-id.json`, writes its own
/// when there is none, and lets the clients create the file but never replace or delete it.
struct ServerVaultIDTests {
    private func put(_ client: any TestClientProtocol, _ data: Data) async throws -> HTTPResponse.Status {
        try await client.execute(
            uri: "/dav/" + SyncedMetadata.vaultIDFile, method: .put, headers: headers(writeSecret),
            body: ByteBuffer(bytes: data)
        ) { $0.status }
    }

    private func fileID(_ root: URL) -> UUID? {
        FileManager.default.contents(atPath: root.appendingPathComponent(SyncedMetadata.vaultIDFile).path)
            .flatMap(SharedVaultID.decode)
    }

    @Test func aVaultWithoutTheFileGetsTheServersOwnID() async throws {
        let env = try await Env()
        let service = try #require(env.server.services.first)
        #expect(service.sharedID == service.vault.id)
        #expect(fileID(env.root) == service.vault.id)
        // The clients see the file and cannot replace or delete it.
        try await env.run { (client: any TestClientProtocol) async throws in
            try await client.execute(
                uri: "/dav/" + SyncedMetadata.vaultIDFile, method: .get, headers: basic(readSecret)
            ) {
                #expect($0.status == .ok && SharedVaultID.decode(Data(body($0).utf8)) == service.vault.id)
            }
            #expect(
                try await put(client, SharedVaultID.encode(UUID()))
                    == .preconditionFailed)
            try await client.execute(
                uri: "/dav/" + SyncedMetadata.vaultIDFile, method: .delete, headers: headers(writeSecret)
            ) { #expect($0.status == .forbidden) }
        }
        #expect(fileID(env.root) == service.vault.id)
    }

    @Test func theIDAClientWroteWins() async throws {
        let shared = UUID()
        let env = try await Env(prepare: { configuration in
            let root = URL(fileURLWithPath: configuration.vaults[0].path)
            try SharedVaultID.encode(shared).write(to: root.appendingPathComponent(SyncedMetadata.vaultIDFile))
        })
        let service = try #require(env.server.services.first)
        #expect(service.sharedID == shared && service.vault.id != shared)
        // The server's own state keeps its own ID.
        #expect(try Vault.open(at: env.root).id == service.vault.id)
    }

    @Test func aFileWithoutAnIDIsLeftAlone() async throws {
        let env = try await Env(prepare: { configuration in
            let root = URL(fileURLWithPath: configuration.vaults[0].path)
            try Data("nonsense".utf8).write(to: root.appendingPathComponent(SyncedMetadata.vaultIDFile))
        })
        let service = try #require(env.server.services.first)
        #expect(service.sharedID == service.vault.id)
        let data = FileManager.default.contents(
            atPath: env.root.appendingPathComponent(SyncedMetadata.vaultIDFile).path)
        #expect(data == Data("nonsense".utf8))
    }

    /// The sync client of the app against the server: it learns the server's ID and never replaces it; a server
    /// without the file gets the client's.
    @Test func theSyncClientFollowsTheRule() async throws {
        let env = try await Env()
        let service = try #require(env.server.services.first)
        let device = UUID()
        try await env.run { (client: any TestClientProtocol) async throws in
            let transport = InProcessTransport(client: client)
            let credentials = StaticCredentialProvider(.bearer(token: writeSecret))
            let url = try #require(URL(string: "http://sync.example/dav/"))
            let profile = try await WebDAVAdapter.probe(
                baseURL: url, credentials: credentials, transport: transport, sleep: { _ in })
            let adapter = WebDAVAdapter(baseURL: url, credentials: credentials, profile: profile, transport: transport)
            #expect(
                try await SharedVaultID.resolve(local: device, adapter: adapter) == .differs(server: service.sharedID))
            try FileManager.default.removeItem(at: env.root.appendingPathComponent(SyncedMetadata.vaultIDFile))
            #expect(try await SharedVaultID.resolve(local: device, adapter: adapter) == .published)
            #expect(try await SharedVaultID.resolve(local: UUID(), adapter: adapter) == .differs(server: device))
        }
        #expect(fileID(env.root) == device)
    }

    @Test func aClientCreatesTheFileOnlyWithAnID() async throws {
        let env = try await Env()
        try FileManager.default.removeItem(at: env.root.appendingPathComponent(SyncedMetadata.vaultIDFile))
        let id = UUID()
        try await env.run { (client: any TestClientProtocol) async throws in
            #expect(try await put(client, Data("{\"vaultID\":\"not an id\"}".utf8)) == .forbidden)
            #expect(try await put(client, SharedVaultID.encode(id)) == .created)
        }
        #expect(fileID(env.root) == id)
    }
}
