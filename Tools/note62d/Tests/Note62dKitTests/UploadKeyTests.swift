import Foundation
import HTTPTypes
import Hummingbird
import HummingbirdTesting
import MCPKit
import NIOCore
import Testing

@testable import Note62dKit

/// The upload key of services (docs/13, "Upload keys"), with synthetic files.
private func send(
    _ client: any TestClientProtocol, _ secret: String?, name: String? = "invoice%20a.pdf",
    _ text: String = "bytes", uri: String = "/upload"
) async throws -> (status: HTTPResponse.Status, body: JSONValue?) {
    var headers = HTTPFields()
    if let secret { headers = bearer(secret) }
    let query = name.map { "?name=\($0)" } ?? ""
    return try await client.execute(
        uri: uri + query, method: .put, headers: headers, body: ByteBuffer(string: text)
    ) { ($0.status, json($0)) }
}

/// A server with a token store that holds one upload key for the folder `Invoices`.
private struct KeyEnv {
    let env: Env
    /// The copy of the store the server reads.
    let serverStore: TokenStore
    let key: String

    init(note: Bool = false, adjust: @escaping (inout ServerConfiguration) -> Void = { _ in }) async throws {
        let base = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("key-\(UUID().uuidString)")
        let vault = base.appendingPathComponent("vault")
        try FileManager.default.createDirectory(
            at: vault.appendingPathComponent("Invoices"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }
        let store = TokenStore(path: base.appendingPathComponent("tokens.json").path)
        key = try TokenCommands.add(
            NewToken(name: "scanner", scopes: ["upload"], folder: "Invoices", note: note), store: store,
            configuration: ServerConfiguration(vaultPath: vault.path))
        let path = base.path + "-tokens.json"
        try FileManager.default.copyItem(atPath: store.url.path, toPath: path)
        serverStore = TokenStore(path: path)
        env = try await Env(
            adjust: {
                $0.tokenStore = path
                adjust(&$0)
            }, hooks: NoteServer.Hooks(registryInterval: 0))
        try FileManager.default.createDirectory(
            at: env.root.appendingPathComponent("Invoices"), withIntermediateDirectories: true)
    }

    var audit: String {
        (try? String(contentsOf: env.base.appendingPathComponent("index-state/audit.log"), encoding: .utf8)) ?? ""
    }

    func names(_ folder: String) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: env.root.appendingPathComponent(folder).path)) ?? [])
            .sorted()
    }
}

struct UploadKeyTests {
    @Test func theKeyAddsAFileToItsFolderAndNothingElse() async throws {
        let setup = try await KeyEnv()
        let key = setup.key
        try await setup.env.run { client in
            let first = try await send(client, key)
            #expect(first.status == .created)
            let path = try #require(first.body?["path"]?.stringValue)
            #expect(path.hasPrefix("Invoices/attachments/invoice a-"), "\(path)")
            let second = try await send(client, key, "other", uri: "/upload")
            #expect(second.body?["path"]?.stringValue != path, "a taken name is never replaced")
            // It opens neither MCP nor WebDAV and reads nothing.
            var headers = bearer(key)
            headers[.contentType] = "application/json"
            let mcp = try await client.execute(uri: "/mcp", method: .post, headers: headers, body: rpc("tools/list")) {
                $0.status
            }
            #expect(mcp == .unauthorized)
            let dav = try await client.execute(uri: "/dav/\(path)", method: .get, headers: bearer(key)) { $0.status }
            #expect(dav == .unauthorized)
            for method in [HTTPRequest.Method.get, .delete] {
                let other = try await client.execute(uri: "/upload?name=a.pdf", method: method, headers: bearer(key)) {
                    $0.status
                }
                #expect(other == .notFound)
            }
        }
        #expect(setup.names("Invoices/attachments").count == 2)
        #expect(setup.names("Invoices") == ["attachments"], "no note unless asked for")
        #expect(setup.audit.contains("scanner"))
        #expect(!setup.audit.contains(key))
    }

    @Test func otherSecretsAndARevokedKeyAreRefused() async throws {
        let setup = try await KeyEnv()
        let key = setup.key
        try await setup.env.run { client in
            for secret in [writeSecret, readSecret, "wrong-secret-0123456789abcdef", nil] {
                let answer = try await send(client, secret)
                #expect(answer.status == .unauthorized)
            }
            try TokenCommands.revoke(name: "scanner", store: setup.serverStore)
            let revoked = try await send(client, key)
            #expect(revoked.status == .unauthorized)
        }
        #expect(setup.names("Invoices").isEmpty)
    }

    @Test func refusedNamesAndSizesStoreNothing() async throws {
        let setup = try await KeyEnv(adjust: { $0.uploads.maxBytes = 5 })
        let key = setup.key
        try await setup.env.run { client in
            for name in [nil, "note.md", "a%2Fb.pdf", "x.n62lock", "noextension"] {
                let answer = try await send(client, key, name: name)
                #expect(answer.status == .badRequest || answer.status == .conflict, "\(name ?? "none")")
            }
            let large = try await send(client, key, "123456")
            #expect(large.status == .contentTooLarge)
        }
        #expect(setup.names("Invoices").isEmpty)
        #expect(setup.audit.contains("refused"))
    }

    @Test func aProtectedOrMissingFolderRefusesTheFile() async throws {
        let setup = try await KeyEnv()
        let key = setup.key
        try Env.write(setup.env.root, ".note62/locked-folders/a.json", #"{"version":1,"path":"Invoices"}"#)
        try await setup.env.run { client in
            let protected = try await send(client, key)
            #expect(protected.status == .conflict)
            try FileManager.default.removeItem(at: setup.env.root.appendingPathComponent("Invoices"))
            try FileManager.default.removeItem(
                at: setup.env.root.appendingPathComponent(".note62/locked-folders"))
            let missing = try await send(client, key)
            #expect(missing.status == .conflict)
        }
        #expect(setup.names("Invoices").isEmpty)
    }

    @Test func aNoteIsMadeForTheFileWhenTheKeyAsksForIt() async throws {
        let setup = try await KeyEnv(note: true)
        let key = setup.key
        try await setup.env.run { client in
            let answer = try await send(client, key)
            #expect(answer.status == .created)
            let note = try #require(answer.body?["note"]?.stringValue)
            let link = try #require(answer.body?["link"]?.stringValue)
            #expect(note.hasPrefix("Invoices/") && note.hasSuffix(".md"), "\(note)")
            let text = try String(contentsOf: setup.env.root.appendingPathComponent(note), encoding: .utf8)
            #expect(text.hasPrefix("# invoice a\n") && text.contains(link), "\(text)")
        }
    }

    @Test func aKeyNeedsOneVaultAFolderAndNoOtherScope() throws {
        let base = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("key-\(UUID().uuidString)")
        try FileManager.default.createDirectory(
            at: base.appendingPathComponent("In"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }
        let store = TokenStore(path: base.appendingPathComponent("tokens.json").path)
        let configuration = ServerConfiguration(vaultPath: base.path)
        let refused = [
            NewToken(name: "a", scopes: ["upload"]),
            NewToken(name: "a", scopes: ["upload", "mcp"], folder: "In"),
            NewToken(name: "a", permission: "write", scopes: ["upload"], folder: "In"),
            NewToken(name: "a", scopes: ["upload"], folder: "../In"),
            NewToken(name: "a", scopes: ["upload"], folder: "Missing"),
            NewToken(name: "a", scopes: ["mcp"], folder: "In"),
        ]
        for request in refused {
            #expect(throws: ConfigurationError.self) {
                _ = try TokenCommands.add(request, store: store, configuration: configuration)
            }
        }
        #expect(throws: ConfigurationError.self) { _ = try ServerConfiguration.scopes(["upload"], "a") }
        _ = try TokenCommands.add(
            NewToken(name: "a", scopes: ["upload"], folder: "In"), store: store, configuration: configuration)
        #expect(try store.load().first?.folder == "In")
    }
}
