import Foundation
import HTTPTypes
import Hummingbird
import HummingbirdTesting
import MCPKit
import Testing
import VaultKit

@testable import Note62dKit

// Operations additions (docs/13): secrets as digests, the token store, limits of requests and of failed logins,
// the metrics, the calendar feeds with Basic and the limit of file watches.

let peerHeader = HTTPField.Name("X-Test-Peer")!
let forwardedHeader = HTTPField.Name("X-Forwarded-For")!
let monitoringSecret = "monitoring-secret-0123456789abc"
let basicFeedSecret = "basic-feed-secret-0123456789abc"
let opsMCPHeaders: HTTPFields = [.contentType: "application/json", .accept: "application/json, text/event-stream"]

/// A request comes from the address the test says in `X-Test-Peer` (the test client has no socket).
let testPeer = NoteServer.Hooks(
    peerAddress: { request, _ in request.headers[peerHeader] }, registryInterval: 0)

func mcpCall(
    _ client: any TestClientProtocol, secret: String?, from peer: String? = nil, forwarded: String? = nil,
    uri: String = "/mcp"
) async throws -> TestResponse {
    var headers = opsMCPHeaders
    if let secret { headers[.authorization] = "Bearer \(secret)" }
    if let peer { headers[peerHeader] = peer }
    if let forwarded { headers[forwardedHeader] = forwarded }
    return try await client.execute(uri: uri, method: .post, headers: headers, body: rpc("tools/list")) { $0 }
}

func httpGet(
    _ client: any TestClientProtocol, _ uri: String, _ fields: [(HTTPField.Name, String)] = []
) async throws -> TestResponse {
    var headers = HTTPFields()
    for (name, value) in fields { headers[name] = value }
    return try await client.execute(uri: uri, method: .get, headers: headers) { $0 }
}

func basicHeader(_ secret: String) -> (HTTPField.Name, String) {
    (.authorization, "Basic " + Data("calendar:\(secret)".utf8).base64EncodedString())
}

func lines(_ box: OpsLog) -> String { box.all.joined(separator: "\n") }

final class OpsLog: @unchecked Sendable {
    private let lock = NSLock()
    private var lines: [String] = []

    func add(_ line: String) {
        lock.lock()
        lines.append(line)
        lock.unlock()
    }

    var all: [String] {
        lock.lock()
        defer { lock.unlock() }
        return lines
    }
}

// MARK: Secrets as digests

struct SecretDigestTests {
    @Test func aDigestIsRecognisedAndAPlainSecretMatchesItsDigest() {
        let digest = SecretDigest.digest(of: readSecret)
        #expect(SecretDigest.isDigest(digest))
        #expect(digest.count == "sha256:".count + 64)
        #expect(SecretDigest.matches(stored: digest, presented: readSecret))
        #expect(!SecretDigest.matches(stored: digest, presented: readSecret + "x"))
        #expect(!SecretDigest.matches(stored: digest, presented: digest))
        #expect(SecretDigest.matches(stored: readSecret, presented: readSecret))
        #expect(!SecretDigest.isDigest("sha256:ABC"))
        #expect(!SecretDigest.isDigest("sha256:" + String(repeating: "A", count: 64)))
    }

    @Test func generatedSecretsAreLongAndDifferent() {
        let a = SecretDigest.generate()
        let b = SecretDigest.generate()
        #expect(a.count == 64 && a != b)
    }

    @Test func aTokenWithADigestOpensTheServerWithTheSecretOnly() async throws {
        let digest = SecretDigest.digest(of: readSecret)
        let env = try await Env(adjust: {
            $0.tokens = [AccessToken(name: "hashed", secret: digest, permission: .read)]
        })
        try await env.run { client in
            try #expect(await mcpCall(client, secret: readSecret).status == .ok)
            try #expect(await mcpCall(client, secret: digest).status == .unauthorized)
            try #expect(await mcpCall(client, secret: "wrong").status == .unauthorized)
        }
    }

    @Test func theConfigurationAcceptsDigestsAndRefusesBrokenOrRepeatedOnes() throws {
        func parse(_ tokens: String) throws -> ServerConfiguration {
            try ServerConfiguration.parse(fileText: "[vault]\npath = \"/v\"\n" + tokens)
        }
        let digest = SecretDigest.digest(of: readSecret)
        let ok = try parse("[[tokens]]\nname = \"a\"\ntoken = \"\(digest)\"\n")
        #expect(ok.tokens[0].secret == digest)
        #expect(throws: ConfigurationError.self) { try parse("[[tokens]]\nname = \"a\"\ntoken = \"sha256:abc\"\n") }
        // A secret and its digest are one secret.
        #expect(throws: ConfigurationError.self) {
            try parse(
                "[[tokens]]\nname = \"a\"\ntoken = \"\(digest)\"\n[[ical.feeds]]\nname = \"f\"\ntoken = \"\(readSecret)\"\n"
            )
        }
    }
}

// MARK: Token store

struct TokenStoreTests {
    private func folder() throws -> URL {
        let url = URL(fileURLWithPath: NSTemporaryDirectory()).resolvingSymlinksInPath()
            .appendingPathComponent("note62d-store-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func configuration(store: URL, tokens: Bool = true) -> ServerConfiguration {
        var configuration = ServerConfiguration(vaultPath: "/unused")
        configuration.tokenStore = store.path
        if tokens { configuration.tokens = [AccessToken(name: "reader", secret: readSecret, permission: .read)] }
        return configuration
    }

    @Test func aTokenOfTheStoreWorksAndOnlyItsDigestIsOnTheDisk() async throws {
        let directory = try folder()
        defer { try? FileManager.default.removeItem(at: directory) }
        let path = directory.appendingPathComponent("tokens.json")
        let store = TokenStore(path: path.path)
        let secret = try TokenCommands.add(
            NewToken(name: "agent", permission: "read", vaults: [], scopes: []), store: store,
            configuration: configuration(store: path))
        let text = try String(contentsOf: path, encoding: .utf8)
        #expect(!text.contains(secret))
        #expect(text.contains(SecretDigest.digest(of: secret)))
        let mode = try FileManager.default.attributesOfItem(atPath: path.path)[.posixPermissions] as? Int
        #expect(mode == 0o600)

        let env = try await Env(adjust: { $0.tokenStore = path.path }, hooks: NoteServer.Hooks(registryInterval: 0))
        try await env.run { client in
            try #expect(await mcpCall(client, secret: secret).status == .ok)
            try #expect(await mcpCall(client, secret: readSecret).status == .ok)
            // The token is read-only, as made.
            try #expect(await mcpCall(client, secret: SecretDigest.digest(of: secret)).status == .unauthorized)
        }
    }

    @Test func aRevokedTokenStopsWorkingAtOnceInARunningServer() async throws {
        let directory = try folder()
        defer { try? FileManager.default.removeItem(at: directory) }
        let path = directory.appendingPathComponent("tokens.json")
        let store = TokenStore(path: path.path)
        let secret = try TokenCommands.add(
            NewToken(name: "agent", permission: "write", vaults: [], scopes: ["mcp", "dav"]), store: store,
            configuration: configuration(store: path))
        let env = try await Env(adjust: { $0.tokenStore = path.path }, hooks: NoteServer.Hooks(registryInterval: 0))
        try await env.run { client in
            try #expect(await mcpCall(client, secret: secret).status == .ok)
            let dav = try await client.execute(
                uri: "/dav/", method: propfind, headers: headers(secret, [(.depth, "1")])
            ) { $0.status }
            #expect(dav.code == 207)
            try TokenCommands.revoke(name: "agent", store: store)
            try #expect(await mcpCall(client, secret: secret).status == .unauthorized)
            let after = try await client.execute(
                uri: "/dav/", method: propfind, headers: headers(secret, [(.depth, "1")])
            ) { $0.status }
            #expect(after == .unauthorized)
        }
        #expect(throws: ConfigurationError.self) { try TokenCommands.revoke(name: "agent", store: store) }
        #expect(throws: ConfigurationError.self) { try TokenCommands.revoke(name: "nobody", store: store) }
    }

    @Test func theChecksOfTheConfigurationApplyToNewTokens() throws {
        let directory = try folder()
        defer { try? FileManager.default.removeItem(at: directory) }
        let path = directory.appendingPathComponent("tokens.json")
        let store = TokenStore(path: path.path)
        let configuration = configuration(store: path)
        func add(_ token: NewToken) throws {
            _ = try TokenCommands.add(token, store: store, configuration: configuration)
        }
        try add(NewToken(name: "one"))
        #expect(throws: ConfigurationError.self) { try add(NewToken(name: "one")) }
        #expect(throws: ConfigurationError.self) { try add(NewToken(name: "reader")) }
        #expect(throws: ConfigurationError.self) { try add(NewToken(name: "two", permission: "admin")) }
        #expect(throws: ConfigurationError.self) { try add(NewToken(name: "two", vaults: ["nowhere"])) }
        #expect(throws: ConfigurationError.self) { try add(NewToken(name: "two", scopes: ["ftp"])) }
        #expect(throws: ConfigurationError.self) {
            try add(NewToken(name: "two", permission: "propose", scopes: ["dav"]))
        }
        #expect(throws: ConfigurationError.self) { try add(NewToken(name: "bad name")) }
    }

    @Test func theListHasNoSecretsAndNoDigests() throws {
        let directory = try folder()
        defer { try? FileManager.default.removeItem(at: directory) }
        let path = directory.appendingPathComponent("tokens.json")
        let store = TokenStore(path: path.path)
        let configuration = configuration(store: path)
        let secret = try TokenCommands.add(
            NewToken(name: "agent", permission: "propose", vaults: [], scopes: []), store: store,
            configuration: configuration)
        try TokenCommands.revoke(name: "agent", store: store)
        let listed = try TokenCommands.list(store: store, configuration: configuration).joined(separator: "\n")
        #expect(listed.contains("agent") && listed.contains("revoked") && listed.contains("reader"))
        #expect(!listed.contains(secret) && !listed.contains("sha256") && !listed.contains(readSecret))
    }

    @Test func aBrokenStoreStopsTheStartAndOpensNothingLater() async throws {
        let directory = try folder()
        defer { try? FileManager.default.removeItem(at: directory) }
        let path = directory.appendingPathComponent("tokens.json")
        try Data("{ not json".utf8).write(to: path)
        await #expect(throws: ConfigurationError.self) {
            _ = try await Env(adjust: { $0.tokenStore = path.path })
        }
        // Mended, then broken while the server runs: the tokens of the store open nothing, the others go on.
        let store = TokenStore(path: path.path)
        try? FileManager.default.removeItem(at: path)
        let secret = try TokenCommands.add(
            NewToken(name: "agent", permission: "read", vaults: [], scopes: []), store: store,
            configuration: configuration(store: path))
        let box = OpsLog()
        let env = try await Env(
            adjust: { $0.tokenStore = path.path }, log: { box.add($0) }, hooks: NoteServer.Hooks(registryInterval: 0))
        try await env.run { client in
            try #expect(await mcpCall(client, secret: secret).status == .ok)
            try Data("{ not json".utf8).write(to: path)
            try #expect(await mcpCall(client, secret: secret).status == .unauthorized)
            try #expect(await mcpCall(client, secret: readSecret).status == .ok)
        }
        #expect(lines(box).contains("token store"))
        #expect(!lines(box).contains(secret))
    }

    @Test func theStoreIsWrittenWithTheRightsOf0600EvenOverAWiderFile() throws {
        let directory = try folder()
        defer { try? FileManager.default.removeItem(at: directory) }
        let path = directory.appendingPathComponent("sub/tokens.json")
        let store = TokenStore(path: path.path)
        // A store that does not exist yet (and whose folder does not either) is made.
        _ = try TokenCommands.add(
            NewToken(name: "one"), store: store, configuration: configuration(store: path))
        try #expect(FileManager.default.attributesOfItem(atPath: path.path)[.posixPermissions] as? Int == 0o600)
        // A file that was readable by everyone is replaced by one that is not.
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: path.path)
        _ = try TokenCommands.add(
            NewToken(name: "two"), store: store, configuration: configuration(store: path))
        try #expect(FileManager.default.attributesOfItem(atPath: path.path)[.posixPermissions] as? Int == 0o600)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: path.path)
        try TokenCommands.revoke(name: "one", store: store)
        try #expect(FileManager.default.attributesOfItem(atPath: path.path)[.posixPermissions] as? Int == 0o600)
        // No temporary file is left.
        let left = try FileManager.default.contentsOfDirectory(atPath: path.deletingLastPathComponent().path)
        #expect(left.filter { $0.hasSuffix(".tmp") }.isEmpty)
    }

    @Test func twoChangesAtTheSameTimeDoNotLoseOneAnother() throws {
        let directory = try folder()
        defer { try? FileManager.default.removeItem(at: directory) }
        let path = directory.appendingPathComponent("tokens.json")
        let store = TokenStore(path: path.path)
        let configuration = configuration(store: path)
        let failures = OpsLog()
        DispatchQueue.concurrentPerform(iterations: 12) { number in
            do {
                _ = try TokenCommands.add(NewToken(name: "agent-\(number)"), store: store, configuration: configuration)
                if number.isMultiple(of: 3) { try TokenCommands.revoke(name: "agent-\(number)", store: store) }
            } catch {
                failures.add("\(error)")
            }
        }
        #expect(failures.all.isEmpty)
        let tokens = try store.load()
        #expect(Set(tokens.map(\.name)) == Set((0..<12).map { "agent-\($0)" }))
        #expect(tokens.filter { $0.revoked != nil }.count == 4)
    }

    @Test func orphanCleanupRemovesOnlyOwnOldTemporaryFiles() throws {
        let directory = try folder()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = TokenStore(path: directory.appendingPathComponent("tokens.json").path)
        let old = Date().addingTimeInterval(-3600)
        func make(_ name: String, modified: Date) throws {
            let file = directory.appendingPathComponent(name)
            try Data("x".utf8).write(to: file)
            try FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: file.path)
        }
        let ownStore = ".tokens.json.\(UUID().uuidString).tmp"
        let ownFirst = ".first-token.txt.\(UUID().uuidString).tmp"
        let young = ".tokens.json.\(UUID().uuidString).tmp"
        let foreign = ".something.tmp"
        let otherTarget = ".other.json.\(UUID().uuidString).tmp"
        let badUUID = ".tokens.json.not-a-uuid.tmp"
        let lowercase = ".tokens.json.\(UUID().uuidString.lowercased()).tmp"
        for name in [ownStore, ownFirst, foreign, otherTarget, badUUID, lowercase] { try make(name, modified: old) }
        try make(young, modified: Date())
        store.removeOrphans()
        let left = Set(try FileManager.default.contentsOfDirectory(atPath: directory.path))
        #expect(!left.contains(ownStore))
        #expect(!left.contains(ownFirst))
        #expect(left.isSuperset(of: [young, foreign, otherTarget, badUUID, lowercase]))
    }

    @Test func aFirstTokenFileThatExistsIsNeverOverwrittenAndLeavesNoStore() throws {
        let directory = try folder()
        defer { try? FileManager.default.removeItem(at: directory) }
        let path = directory.appendingPathComponent("tokens.json")
        let first = directory.appendingPathComponent("first-token.txt")
        try Data("nobody read this yet\n".utf8).write(to: first)
        var empty = ServerConfiguration(vaultPath: "/unused")
        empty.tokenStore = path.path
        let store = TokenStore(path: path.path)
        #expect(throws: ConfigurationError.self) {
            try TokenCommands.createFirstToken(store: store, configuration: empty)
        }
        try #expect(String(contentsOf: first, encoding: .utf8) == "nobody read this yet\n")
        #expect(!store.exists)
        // The file is there to be read, and the start says so while it is.
        #expect(store.firstTokenFile == first)
        try FileManager.default.removeItem(at: first)
        #expect(store.firstTokenFile == nil)
        try #expect(TokenCommands.createFirstToken(store: store, configuration: empty) != nil)
        #expect(store.firstTokenFile == first)
        try #expect(FileManager.default.attributesOfItem(atPath: first.path)[.posixPermissions] as? Int == 0o600)
    }

    @Test func aStoreThatCannotBeWrittenTakesTheFirstTokenFileWithIt() throws {
        let directory = try folder()
        defer { try? FileManager.default.removeItem(at: directory) }
        // The name is as long as a file name may be, so the lock file still fits but the temporary file of the store
        // does not: the write of the store fails after the secret was written.
        let path = directory.appendingPathComponent(String(repeating: "t", count: 250))
        var empty = ServerConfiguration(vaultPath: "/unused")
        empty.tokenStore = path.path
        let store = TokenStore(path: path.path)
        #expect(throws: ConfigurationError.self) {
            try TokenCommands.createFirstToken(store: store, configuration: empty)
        }
        #expect(store.firstTokenFile == nil)
        #expect(!store.exists)
    }

    @Test func aTokenOfTheStoreOpensOnlyItsVaultsAndItsScopes() async throws {
        let directory = try folder()
        defer { try? FileManager.default.removeItem(at: directory) }
        for name in ["a", "b"] {
            try Env.write(directory.appendingPathComponent(name), "Poznámka \(name).md", "# \(name)\n")
            _ = try Vault.open(at: directory.appendingPathComponent(name))
        }
        let path = directory.appendingPathComponent("state/tokens.json")
        var configuration = ServerConfiguration(
            vaults: ["a", "b"].map {
                VaultConfiguration(
                    name: $0, path: directory.appendingPathComponent($0).path,
                    indexDirectory: directory.appendingPathComponent("i-\($0)").path)
            })
        configuration.tokenStore = path.path
        configuration.davEnabled = true
        let store = TokenStore(path: path.path)
        let mcpSecret = try TokenCommands.add(
            NewToken(name: "agent-a", vaults: ["a"], scopes: ["mcp"]), store: store, configuration: configuration)
        let syncSecret = try TokenCommands.add(
            NewToken(name: "sync-b", permission: "write", vaults: ["b"], scopes: ["dav"]), store: store,
            configuration: configuration)
        let server = try NoteServer(
            configuration: configuration, extraTools: [], log: { _ in }, hooks: NoteServer.Hooks(registryInterval: 0))
        try await server.synchronize()
        try await server.makeApplication().test(.router) { client in
            try #expect(await mcpCall(client, secret: mcpSecret, uri: "/v/a/mcp").status == .ok)
            // Another vault is a wrong secret, for MCP and for WebDAV.
            try #expect(await mcpCall(client, secret: mcpSecret, uri: "/v/b/mcp").status == .unauthorized)
            // The scope: a token for MCP is no sync token, a sync token is no agent token.
            let dav = try await client.execute(
                uri: "/v/a/dav/", method: propfind, headers: headers(mcpSecret, [(.depth, "1")])
            ) { $0.status }
            #expect(dav == .unauthorized)
            try #expect(await mcpCall(client, secret: syncSecret, uri: "/v/b/mcp").status == .unauthorized)
            let sync = try await client.execute(
                uri: "/v/b/dav/", method: propfind, headers: headers(syncSecret, [(.depth, "1")])
            ) { $0 }
            #expect(sync.status.code == 207)
            let listed = hrefs(sync).joined()
            #expect(listed.contains("Poznámka b.md") && !listed.contains("Poznámka a.md"))
            let other = try await client.execute(
                uri: "/v/a/dav/", method: propfind, headers: headers(syncSecret, [(.depth, "1")])
            ) { $0.status }
            #expect(other == .unauthorized)
        }
    }

    @Test func theFirstStartMakesOneReadOnlyTokenWhoseSecretIsInAFileOnly() async throws {
        let directory = try folder()
        defer { try? FileManager.default.removeItem(at: directory) }
        let path = directory.appendingPathComponent("state/tokens.json")
        let store = TokenStore(path: path.path)
        var empty = ServerConfiguration(vaultPath: "/unused")
        empty.tokenStore = path.path
        // Something else already opens the server: nothing is made.
        try #expect(
            TokenCommands.createFirstToken(store: store, configuration: configuration(store: path)) == nil)
        let file = try #require(try TokenCommands.createFirstToken(store: store, configuration: empty))
        let secret = try String(contentsOf: file, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
        #expect(secret.count == 64)
        let mode = try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int
        #expect(mode == 0o600)
        let stored = try String(contentsOf: path, encoding: .utf8)
        #expect(!stored.contains(secret))
        // A second start finds the store and makes nothing.
        try #expect(TokenCommands.createFirstToken(store: store, configuration: empty) == nil)
        let env = try await Env(
            adjust: {
                $0.tokens = []; $0.tokenStore = path.path
            }, hooks: NoteServer.Hooks(registryInterval: 0))
        try await env.run { client in
            try #expect(await mcpCall(client, secret: secret).status == .ok)
        }
    }
}

struct OperationsConfigurationTests {
    private func parse(_ file: String, _ environment: [String: String] = [:]) throws -> ServerConfiguration {
        try ServerConfiguration.parse(fileText: "[vault]\npath = \"/v\"\n" + file, environment: environment)
    }

    @Test func anOldConfigurationHasTheSameDefaults() throws {
        let configuration = try ServerConfiguration.parse(fileText: "[vault]\npath = \"/v\"\n")
        #expect(configuration.monitoring == MonitoringConfiguration())
        #expect(!configuration.monitoring.metrics && configuration.monitoring.healthzPublic)
        #expect(configuration.rateLimit == RateLimitConfiguration())
        #expect(configuration.rateLimit.trustedProxies.isEmpty)
        #expect(configuration.tokenStore == nil)
    }

    @Test func readsTheNewSections() throws {
        let configuration = try parse(
            """
            [server]
            token_store = "/state/tokens.json"
            [monitoring]
            metrics = true
            token = "\(monitoringSecret)"
            healthz_public = false
            [rate_limit]
            requests_per_minute = 100
            dav_requests_per_minute = 200
            feed_requests_per_minute = 5
            failed_logins = 7
            failed_login_window_seconds = 60
            lockout_seconds = 30
            trusted_proxies = ["10.0.0.0/8", "::1"]
            """)
        #expect(configuration.tokenStore == "/state/tokens.json")
        #expect(configuration.monitoring.metrics && !configuration.monitoring.healthzPublic)
        #expect(configuration.rateLimit.requestsPerMinute == 100)
        #expect(configuration.rateLimit.davRequestsPerMinute == 200)
        #expect(configuration.rateLimit.feedRequestsPerMinute == 5)
        #expect(configuration.rateLimit.failedLogins == 7)
        #expect(configuration.rateLimit.lockoutSeconds == 30)
        #expect(configuration.rateLimit.trustedProxies == ["10.0.0.0/8", "::1"])
    }

    @Test func theEnvironmentWins() throws {
        let configuration = try parse(
            "[rate_limit]\nrequests_per_minute = 100\n",
            [
                "NOTE62D_REQUESTS_PER_MINUTE": "50", "NOTE62D_METRICS": "true",
                "NOTE62D_METRICS_TOKEN": monitoringSecret,
                "NOTE62D_TRUSTED_PROXIES": "10.0.0.1, 10.0.0.2", "NOTE62D_TOKEN_STORE": "/t.json",
                "NOTE62D_FAILED_LOGINS": "3",
            ])
        #expect(configuration.rateLimit.requestsPerMinute == 50 && configuration.rateLimit.failedLogins == 3)
        #expect(configuration.monitoring.metrics && configuration.monitoring.token == monitoringSecret)
        #expect(configuration.rateLimit.trustedProxies == ["10.0.0.1", "10.0.0.2"])
        #expect(configuration.tokenStore == "/t.json")
    }

    @Test func theTokenStoreMustLieOutsideEveryVault() throws {
        let base = URL(fileURLWithPath: NSTemporaryDirectory()).resolvingSymlinksInPath()
            .appendingPathComponent("note62d-cfg-\(UUID().uuidString)", isDirectory: true)
        let vault = base.appendingPathComponent("vault", isDirectory: true)
        let outside = base.appendingPathComponent("state", isDirectory: true)
        try FileManager.default.createDirectory(
            at: vault.appendingPathComponent("sub"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        let link = base.appendingPathComponent("link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: vault)
        defer { try? FileManager.default.removeItem(at: base) }
        func text(_ store: String) -> String {
            "[vault]\npath = \"\(vault.path)\"\n[server]\ntoken_store = \"\(store)\"\n"
        }
        let inside = vault.appendingPathComponent("tokens.json").path
        let nested = vault.appendingPathComponent("sub/new/tokens.json").path
        let throughLink = link.appendingPathComponent("tokens.json").path
        let ok = outside.appendingPathComponent("tokens.json").path
        for bad in [inside, nested, throughLink] {
            #expect(throws: ConfigurationError.self) { try ServerConfiguration.parse(fileText: text(bad)) }
        }
        #expect(throws: ConfigurationError.self) {
            try ServerConfiguration.parse(
                fileText: "[vault]\npath = \"\(vault.path)\"\n", environment: ["NOTE62D_TOKEN_STORE": inside])
        }
        let configuration = try ServerConfiguration.parse(fileText: text(ok))
        #expect(configuration.tokenStore == ok)
        #expect(!FileManager.default.fileExists(atPath: inside))
    }

    @Test func mistakesStopTheStart() {
        #expect(throws: ConfigurationError.self) { try parse("[monitoring]\nmetrics = true\n") }
        #expect(throws: ConfigurationError.self) { try parse("[monitoring]\nhealthz_public = false\n") }
        #expect(throws: ConfigurationError.self) { try parse("[monitoring]\nmetrics = true\ntoken = \"short\"\n") }
        #expect(throws: ConfigurationError.self) { try parse("[monitoring]\nbanana = 1\n") }
        #expect(throws: ConfigurationError.self) { try parse("[rate_limit]\nbanana = 1\n") }
        #expect(throws: ConfigurationError.self) { try parse("[rate_limit]\nrequests_per_minute = -1\n") }
        #expect(throws: ConfigurationError.self) { try parse("[rate_limit]\nlockout_seconds = 0\n") }
        #expect(throws: ConfigurationError.self) { try parse("[rate_limit]\ntrusted_proxies = [\"banana\"]\n") }
        #expect(throws: ConfigurationError.self) { try parse("", ["NOTE62D_REQUESTS_PER_MINUTE": "many"]) }
        // The monitoring token must not be a token of something else.
        #expect(throws: ConfigurationError.self) {
            try parse(
                "[monitoring]\nmetrics = true\ntoken = \"\(readSecret)\"\n[[tokens]]\nname = \"a\"\ntoken = \"\(readSecret)\"\n"
            )
        }
    }
}
