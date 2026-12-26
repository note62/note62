import Foundation
import HTTPTypes
import Hummingbird
import HummingbirdTesting
import MCPKit
import Testing
import VaultKit

@testable import Note62dKit

private let mainSecret = "main-secret-0123456789abcdefgh"
private let sandboxSecret = "sandbox-secret-0123456789abcdef"
private let bothSecret = "both-secret-0123456789abcdefghi"
private let mainFeed = "main-feed-secret-0123456789abc"
private let sandboxFeed = "sandbox-feed-secret-0123456789a"

/// Two vaults in one instance: `main` (also at the addresses without a prefix) and `sandbox`.
private final class TwoVaults: @unchecked Sendable {
    let base: URL
    let main: URL
    let sandbox: URL
    let server: NoteServer

    init(defaultVault: String? = "main", adjust: (inout ServerConfiguration) -> Void = { _ in }) async throws {
        base = URL(fileURLWithPath: NSTemporaryDirectory()).resolvingSymlinksInPath()
            .appendingPathComponent("note62d-\(UUID().uuidString)", isDirectory: true)
        main = base.appendingPathComponent("main", isDirectory: true)
        sandbox = base.appendingPathComponent("sandbox", isDirectory: true)
        try Env.write(main, "Hlavní.md", "# Hlavní\n\n- [ ] Úkol hlavního @2026-12-18\n")
        try Env.write(sandbox, "Pískoviště.md", "# Pískoviště\n\n- [ ] Úkol pískoviště @2026-12-19\n")
        _ = try Vault.open(at: main)
        _ = try Vault.open(at: sandbox)
        var configuration = ServerConfiguration(
            vaults: [
                VaultConfiguration(
                    name: "main", path: main.path, indexDirectory: base.appendingPathComponent("i1").path),
                VaultConfiguration(
                    name: "sandbox", path: sandbox.path, indexDirectory: base.appendingPathComponent("i2").path),
            ], defaultVault: defaultVault)
        configuration.tokens = [
            AccessToken(name: "m", secret: mainSecret, permission: .write, vaults: ["main"], scopes: [.mcp, .dav]),
            AccessToken(
                name: "s", secret: sandboxSecret, permission: .write, vaults: ["sandbox"], scopes: [.mcp, .dav]),
            AccessToken(
                name: "b", secret: bothSecret, permission: .read, vaults: ["main", "sandbox"], scopes: [.mcp, .dav]),
        ]
        var feedA = CalendarFeed(name: "a", secret: mainFeed)
        feedA.vault = "main"
        var feedB = CalendarFeed(name: "b", secret: sandboxFeed)
        feedB.vault = "sandbox"
        configuration.feeds = [feedA, feedB]
        configuration.davEnabled = true
        adjust(&configuration)
        server = try NoteServer(configuration: configuration, log: { _ in })
        try await server.synchronize()
    }

    deinit { try? FileManager.default.removeItem(at: base) }

    func run(_ body: @escaping @Sendable (any TestClientProtocol) async throws -> Void) async throws {
        try await server.makeApplication().test(.router, body)
    }
}

private func status(
    _ client: any TestClientProtocol, _ uri: String, method: HTTPRequest.Method = .get, _ headers: HTTPFields = [:]
) async throws -> HTTPResponse.Status {
    try await client.execute(uri: uri, method: method, headers: headers) { $0.status }
}

struct MultiVaultRoutingTests {
    @Test func theHistoryOfAVaultThatIsNotServedStaysProtected() async throws {
        let env = try await TwoVaults()
        try Data("{".utf8).write(to: env.sandbox.appendingPathComponent(".note62/settings.json"))
        var configuration = env.server.configuration
        configuration.vaults[1].stateDirectory = env.main.appendingPathComponent("history").path
        #expect(throws: ConfigurationError.self) {
            _ = try NoteServer(configuration: configuration, log: { _ in })
        }
    }

    @Test func theFoldersOfARefusedVaultAreKnownWhenItsSettingsAreOnlyAPlaceholder() async throws {
        let env = try await TwoVaults()
        let placeholder = env.sandbox.appendingPathComponent(".note62/.settings.json.icloud")
        try Data().write(to: placeholder)
        let refused = try NoteServer.openVaults(env.server.configuration).refused
        #expect(refused.map(\.name) == ["sandbox"])
        #expect(refused.first?.index != nil)
        #expect(refused.first?.state != nil)
    }

    @Test func aVaultWithDamagedSettingsIsNotServedAndTheOthersAre() async throws {
        let env = try await TwoVaults()
        let settings = env.sandbox.appendingPathComponent(".note62/settings.json")
        try Data("{".utf8).write(to: settings)
        let server = try NoteServer(configuration: env.server.configuration, log: { _ in })
        try await server.synchronize()
        try await server.makeApplication().test(.router) { client in
            let depth = headers(bothSecret, [(.depth, "0")])
            let main = try await status(client, "/v/main/dav/", method: propfind, depth)
            #expect(main.code == 207)
            let sandbox = try await status(client, "/v/sandbox/dav/", method: propfind, depth)
            #expect(sandbox == .serviceUnavailable)
            let nobody = try await status(client, "/v/sandbox/dav/", method: propfind)
            #expect(nobody == .unauthorized)
            let health = try await status(client, "/healthz")
            #expect(health == .serviceUnavailable)
        }
        // With no vault left to serve the start is refused.
        try Data("{".utf8).write(to: env.main.appendingPathComponent(".note62/settings.json"))
        #expect(throws: ConfigurationError.self) {
            _ = try NoteServer(configuration: env.server.configuration, log: { _ in })
        }
    }

    @Test func everyVaultHasItsOwnAddressesAndTheDefaultAlsoHasThePlainOnes() async throws {
        let env = try await TwoVaults()
        try await env.run { client in
            func names(_ uri: String, _ secret: String) async throws -> [String] {
                try await client.execute(uri: uri, method: propfind, headers: headers(secret, [(.depth, "1")])) {
                    hrefs($0)
                }
            }
            let plain = try await names("/dav/", mainSecret)
            let prefixed = try await names("/v/main/dav/", mainSecret)
            let other = try await names("/v/sandbox/dav/", sandboxSecret)
            #expect(plain.joined().contains("Hlavní.md"))
            #expect(prefixed.joined().contains("/v/main/dav/Hlavní.md"))
            #expect(other.joined().contains("/v/sandbox/dav/Pískoviště.md"))
            #expect(!other.joined().contains("Hlavní"))
        }
    }

    @Test func withoutADefaultVaultThePlainAddressesAreNotThere() async throws {
        let env = try await TwoVaults(defaultVault: nil)
        try await env.run { client in
            let outcome1 = try await status(client, "/dav/", method: propfind, basic(mainSecret))
            #expect(outcome1 == .notFound)
            let outcome2 = try await status(client, "/dav/", method: propfind)
            #expect(outcome2 == .unauthorized)
            #expect(
                try await status(client, "/v/main/dav/", method: propfind, headers(mainSecret, [(.depth, "0")])).code
                    == 207)
        }
    }

    @Test func mcpAndCalendarsAreScopedToo() async throws {
        let env = try await TwoVaults()
        try await env.run { client in
            func notes(_ uri: String, _ secret: String) async throws -> String {
                var fields = bearer(secret)
                fields[.contentType] = "application/json"
                fields[.accept] = "application/json, text/event-stream"
                let call = rpc("tools/call", ["name": "list_notes", "arguments": [:]])
                return try await client.execute(uri: uri, method: .post, headers: fields, body: call) { body($0) }
            }
            let main = try await notes("/mcp", mainSecret)
            #expect(main.contains("Hlavní.md") && !main.contains("Pískoviště"))
            let sandbox = try await notes("/v/sandbox/mcp", sandboxSecret)
            #expect(sandbox.contains("Pískoviště.md") && !sandbox.contains("Hlavní"))

            try await client.execute(uri: "/v/main/ical/\(mainFeed)/tasks.ics", method: .get) {
                #expect($0.status == .ok)
                #expect(body($0).contains("Úkol hlavního") || body($0).contains("hlavního"))
                #expect(!body($0).contains("pískoviště"))
            }
            // The feed secret of one vault is not a feed of the other.
            let outcome3 = try await status(client, "/v/sandbox/ical/\(mainFeed)/tasks.ics")
            #expect(outcome3 == .notFound)
            let outcome4 = try await status(client, "/v/main/ical/\(sandboxFeed)/tasks.ics")
            #expect(outcome4 == .notFound)
            let outcome5 = try await status(client, "/ical/\(sandboxFeed)/tasks.ics")
            #expect(outcome5 == .notFound)
            let outcome6 = try await status(client, "/v/none/ical/\(mainFeed)/tasks.ics")
            #expect(outcome6 == .notFound)
        }
    }

    @Test func healthAnswersEveryoneTheSameAndOnlyTheMonitoringTokenSeesTheVaults() async throws {
        let monitoring = "monitoring-secret-0123456789abc"
        let env = try await TwoVaults(adjust: {
            $0.monitoring.metrics = true
            $0.monitoring.token = monitoring
        })
        try await env.run { client in
            // A token of a vault, a wrong one and none give the same answer: it does not tell whether a token is valid.
            var answers: [String] = []
            for headers in [HTTPFields(), bearer(sandboxSecret), bearer("wrong-wrong-wrong-wrong-0")] {
                try await client.execute(uri: "/healthz", method: .get, headers: headers) {
                    #expect($0.status == .ok)
                    #expect(json($0)?["vaults"] == nil)
                    #expect(!body($0).contains("sandbox") && !body($0).contains("main"))
                    answers.append(body($0))
                }
            }
            #expect(Set(answers).count == 1)
            try await client.execute(uri: "/healthz", method: .get, headers: bearer(monitoring)) {
                #expect(json($0)?["vaults"]?["sandbox"] == "ok")
                #expect(json($0)?["vaults"]?["main"] == "ok")
            }
        }
    }
}

struct MultiVaultIsolationTests {
    @Test func theCredentialsOfOneVaultOpenNoOther() async throws {
        let env = try await TwoVaults()
        try await env.run { client in
            for (uri, secret) in [
                ("/v/sandbox/dav/", mainSecret), ("/v/main/dav/", sandboxSecret), ("/dav/", sandboxSecret),
            ] {
                let outcome7 = try await status(client, uri, method: propfind, basic(secret))
                #expect(outcome7 == .unauthorized, "\(uri)")
                let outcome8 = try await status(client, uri, method: propfind, bearer(secret))
                #expect(outcome8 == .unauthorized, "\(uri)")
            }
            var fields = bearer(mainSecret)
            fields[.contentType] = "application/json"
            fields[.accept] = "application/json, text/event-stream"
            let mcpStatus = try await client.execute(
                uri: "/v/sandbox/mcp", method: .post, headers: fields, body: rpc("tools/list")
            ) { $0.status }
            #expect(mcpStatus == .unauthorized)
            // A token with both vaults opens both, a read token still cannot write.
            #expect(
                try await status(client, "/v/sandbox/dav/", method: propfind, headers(bothSecret, [(.depth, "0")])).code
                    == 207)
            let readOnlyPut = try await client.execute(
                uri: "/v/sandbox/dav/x.md", method: .put, headers: basic(bothSecret), body: ByteBuffer(string: "x")
            ) { $0.status }
            #expect(readOnlyPut == .forbidden)
        }
    }

    @Test func anUnknownVaultCannotBeToldApartFromABadLogin() async throws {
        let env = try await TwoVaults()
        try await env.run { client in
            for secret in [nil, "wrong-secret-0123456789abcdefgh", mainSecret] as [String?] {
                let fields = secret.map { basic($0) } ?? [:]
                let unknown = try await client.execute(uri: "/v/ghost/dav/", method: propfind, headers: fields) {
                    ($0.status, $0.headers[.wwwAuthenticate])
                }
                let known = try await client.execute(uri: "/v/sandbox/dav/", method: propfind, headers: fields) {
                    ($0.status, $0.headers[.wwwAuthenticate])
                }
                // For `mainSecret` the sandbox is refused (401) while a vault that is not there is 404: only
                // someone with a token learns this, and nothing is told about a login that is wrong.
                if secret == mainSecret {
                    #expect(unknown.0 == .notFound)
                    #expect(known.0 == .unauthorized)
                } else {
                    #expect(unknown.0 == .unauthorized && known.0 == .unauthorized)
                    #expect(unknown.1 == known.1)
                }
            }
        }
    }

    @Test func aWriteToOneVaultIsNotInTheChangesOfAnother() async throws {
        let env = try await TwoVaults()
        try await env.run { client in
            func cursor(_ base: String, _ secret: String) async throws -> String {
                try await client.execute(uri: base + "/dav/.note62d/changes", method: .get, headers: basic(secret)) {
                    json($0)?["cursor"]?.stringValue ?? ""
                }
            }
            func paths(_ base: String, _ secret: String, since: String) async throws -> (paths: [String], reset: Bool) {
                let query = "?since=" + since.addingPercentEncoding(withAllowedCharacters: .alphanumerics)!
                return try await client.execute(
                    uri: base + "/dav/.note62d/changes" + query, method: .get, headers: basic(secret)
                ) {
                    (
                        json($0)?["paths"]?.arrayValue?.compactMap(\.stringValue) ?? [],
                        json($0)?["reset"] == true
                    )
                }
            }
            let mainCursor = try await cursor("/v/main", mainSecret)
            let sandboxCursor = try await cursor("/v/sandbox", sandboxSecret)
            #expect(mainCursor != sandboxCursor)
            let created = try await client.execute(
                uri: "/v/main/dav/only-main.md", method: .put, headers: basic(mainSecret), body: ByteBuffer(string: "x")
            ) { $0.status }
            #expect(created == .created)
            let mine = try await paths("/v/main", mainSecret, since: mainCursor)
            #expect(mine.paths == ["only-main.md"])
            let other = try await paths("/v/sandbox", sandboxSecret, since: sandboxCursor)
            #expect(other.paths.isEmpty && !other.reset)
            // The cursor of one vault means nothing to the other.
            let foreign = try await paths("/v/sandbox", sandboxSecret, since: mainCursor)
            #expect(foreign.reset)
            #expect(!FileManager.default.fileExists(atPath: env.sandbox.appendingPathComponent("only-main.md").path))
        }
    }

    @Test func aMoveCannotLeaveTheVault() async throws {
        let env = try await TwoVaults()
        try await env.run { client in
            let result = try await status(
                client, "/v/main/dav/Hlavn%C3%AD.md", method: move,
                headers(mainSecret, [(.destination, "/v/sandbox/dav/x.md")]))
            #expect(result == .badGateway)
            #expect(!FileManager.default.fileExists(atPath: env.sandbox.appendingPathComponent("x.md").path))
        }
    }
}

struct MultiVaultConfigurationTests {
    private func parse(_ text: String, _ environment: [String: String] = [:]) throws -> ServerConfiguration {
        try ServerConfiguration.parse(fileText: text, environment: environment)
    }

    private func message(_ text: String, _ environment: [String: String] = [:]) -> String? {
        do {
            _ = try parse(text, environment)
            return nil
        } catch let error as ConfigurationError {
            return error.message
        } catch {
            return "\(error)"
        }
    }

    @Test func theOldSingleVaultConfigurationStillWorks() throws {
        let configuration = try parse(
            """
            [vault]
            path = "/data/vault"
            exclude = ["Private"]
            [[tokens]]
            name = "claude"
            token = "claude-secret-0123456789abcdef"
            [[ical.feeds]]
            name = "All"
            token = "feed-all-secret-0123456789abc"
            """)
        #expect(configuration.vaults.count == 1)
        #expect(configuration.vaults[0].name == ServerConfiguration.defaultVaultName)
        #expect(configuration.defaultVault == configuration.vaults[0].name)
        #expect(configuration.vaultPath == "/data/vault")
        #expect(configuration.excludedFolders == ["Private"])
        #expect(configuration.tokens[0].vaults == nil)
        #expect(configuration.feeds[0].vault == configuration.vaults[0].name)
        #expect(!configuration.davEnabled && !configuration.trustForwardedHeaders)
        #expect(configuration.tokens[0].scopes == [.mcp])
        #expect(configuration.maxRequestBytes == ServerConfiguration.defaultMaxRequestBytes)
    }

    @Test func readsSeveralVaults() throws {
        let configuration = try parse(
            """
            [[vaults]]
            name = "main"
            path = "/data/main"
            index_dir = "/data/index/main"
            exclude = ["Private"]

            [[vaults]]
            name = "sandbox"
            path = "/data/sandbox"

            [dav]
            max_request_bytes = 5000000

            [server]
            trust_forwarded_headers = true
            public_path = "/notes/"

            [[tokens]]
            name = "a"
            token = "a-secret-0123456789abcdefghij"
            permission = "write"
            vaults = ["main", "sandbox"]

            [[ical.feeds]]
            name = "f"
            token = "feed-secret-0123456789abcdef"
            vault = "sandbox"
            """)
        #expect(configuration.vaults.map(\.name) == ["main", "sandbox"])
        #expect(configuration.defaultVault == nil)
        #expect(configuration.vaults[0].excludedFolders == ["Private"])
        #expect(configuration.vaults[1].excludedFolders.isEmpty)
        #expect(configuration.tokens[0].vaults == ["main", "sandbox"])
        #expect(configuration.feeds[0].vault == "sandbox")
        #expect(configuration.maxRequestBytes == 5_000_000)
        #expect(configuration.trustForwardedHeaders)
        #expect(configuration.publicPath == "/notes")
    }

    @Test func aVaultSectionAndTheListCanBeCombined() throws {
        let configuration = try parse(
            """
            [vault]
            path = "/data/main"
            [[vaults]]
            name = "sandbox"
            path = "/data/sandbox"
            [[tokens]]
            name = "a"
            token = "a-secret-0123456789abcdefghij"
            vaults = ["default"]
            """)
        #expect(configuration.vaults.map(\.name) == ["default", "sandbox"])
        #expect(configuration.defaultVault == "default")
    }

    @Test func refusesUnsafeNamesAndMistakes() {
        func vaults(_ extra: String, name: String = "main") -> String {
            "[[vaults]]\nname = \"\(name)\"\npath = \"/data/a\"\n" + extra
        }
        for bad in [
            "", "a/b", "..", "a b", "Main", "-x", "v", "healthz", "mcp", "dav", "ical",
            String(repeating: "a", count: 65),
        ] {
            #expect(message(vaults("", name: bad)) != nil, "\(bad)")
        }
        #expect(message(vaults("[[vaults]]\nname = \"main\"\npath = \"/data/b\"\n"))?.contains("named 'main'") == true)
        #expect(message(vaults("[[vaults]]\nname = \"x\"\npath = \"/data/a/\"\n"))?.contains("same path") == true)
        #expect(message(vaults("[[vaults]]\nname = \"x\"\n")) != nil)
        let two = vaults("[[vaults]]\nname = \"b\"\npath = \"/data/b\"\n")
        let token = "[[tokens]]\nname = \"t\"\ntoken = \"t-secret-0123456789abcdefghij\"\n"
        #expect(message(two + token)?.contains("needs vaults") == true)
        #expect(message(two + token + "vaults = [\"zzz\"]")?.contains("unknown vault 'zzz'") == true)
        #expect(message(two + token + "vaults = []")?.contains("empty") == true)
        let feed = "[[ical.feeds]]\nname = \"f\"\ntoken = \"f-secret-0123456789abcdefghij\"\n"
        #expect(message(two + feed)?.contains("needs vault") == true)
        #expect(message(two + feed + "vault = \"zzz\"")?.contains("unknown vault") == true)
        #expect(message(vaults("[server]\npublic_path = \"/a/../b\"")) != nil)
    }

    @Test func tokensFromTheEnvironmentCanNameVaults() throws {
        let configuration = try parse(
            "[[vaults]]\nname = \"a\"\npath = \"/data/a\"\n[[vaults]]\nname = \"b\"\npath = \"/data/b\"\n",
            ["NOTE62D_TOKENS": "agent@a+b:read:agent-secret-0123456789abcd"])
        #expect(configuration.tokens[0].name == "agent")
        #expect(configuration.tokens[0].vaults == ["a", "b"])
    }

    @Test func tokenScopesInTheEnvironment() throws {
        func token(_ entry: String) throws -> AccessToken {
            try parse(
                "[[vaults]]\nname = \"a\"\npath = \"/data/a\"\n[[vaults]]\nname = \"b\"\npath = \"/data/b\"\n",
                ["NOTE62D_TOKENS": entry]
            ).tokens[0]
        }
        let both = try token("sync@a+b#mcp+dav:write:sync-secret-0123456789abcdef")
        #expect(both.name == "sync" && both.vaults == ["a", "b"] && both.scopes == [.mcp, .dav])
        #expect(try token("sync@a#dav:read:sync-secret-0123456789abcdef").scopes == [.dav])
        // Without `#` the token is an MCP token only, and without `@` there is no list (an error with two vaults).
        #expect(try token("agent@a:read:agent-secret-0123456789abcd").scopes == [.mcp])
        #expect(
            message("[vault]\npath = \"/v\"\n", ["NOTE62D_TOKENS": "x#dav:read:agent-secret-0123456789abcd"]) == nil)
        // The secret may hold the characters of the syntax: only the first two `:` split.
        let odd = try token("odd@a#dav:write:a:b@c#d+e-0123456789abcdef")
        #expect(odd.name == "odd" && odd.secret == "a:b@c#d+e-0123456789abcdef" && odd.scopes == [.dav])
        // The order is `@vaults#scopes`; the other one is a scope called `dav@a`.
        for bad in [
            "x#dav@a:read:agent-secret-0123456789abcd", "x#:read:agent-secret-0123456789abcd",
            "x@a#zzz:read:agent-secret-0123456789abcd", "x@a#mcp+:read:agent-secret-0123456789abcd",
            "x@:read:agent-secret-0123456789abcd",
        ] {
            #expect(
                message(
                    "[[vaults]]\nname = \"a\"\npath = \"/data/a\"\n[[vaults]]\nname = \"b\"\npath = \"/data/b\"\n",
                    ["NOTE62D_TOKENS": bad]) != nil, "\(bad)")
        }
    }

    @Test func tokenScopesInTheFile() throws {
        let vault = "[vault]\npath = \"/v\"\n[[tokens]]\nname = \"t\"\ntoken = \"t-secret-0123456789abcdefghij\"\n"
        #expect(try parse(vault + "scopes = [\"dav\"]").tokens[0].scopes == [.dav])
        #expect(try parse(vault + "scopes = [\"dav\", \"mcp\"]").tokens[0].scopes == [.dav, .mcp])
        #expect(try parse(vault).tokens[0].scopes == [.mcp])
        #expect(message(vault + "scopes = [\"zzz\"]")?.contains("unknown scope 'zzz'") == true)
        #expect(message(vault + "scopes = [\"ical\"]")?.contains("unknown scope") == true)
        #expect(message(vault + "scopes = []")?.contains("empty") == true)
        #expect(message(vault + "scopes = \"dav\"") != nil)
    }

    @Test func allowInitIsPerVaultInTheList() throws {
        let configuration = try parse(
            "[[vaults]]\nname = \"a\"\npath = \"/data/a\"\nallow_init = true\n"
                + "[[vaults]]\nname = \"b\"\npath = \"/data/b\"\n")
        #expect(configuration.vaults.map(\.allowInit) == [true, false])
        #expect(!configuration.allowInit)
        #expect(message("[[vaults]]\nname = \"a\"\npath = \"/data/a\"\nallow_init = \"yes\"\n") != nil)
    }
}

/// `allow_init` of one `[[vaults]]` entry sets up that folder only; another folder that is not a vault still stops
/// the start.
struct MultiVaultInitTests {
    private func configuration(base: URL, allowA: Bool, allowB: Bool) -> ServerConfiguration {
        var a = VaultConfiguration(
            name: "a", path: base.appendingPathComponent("a").path,
            indexDirectory: base.appendingPathComponent("ia").path)
        a.allowInit = allowA
        var b = VaultConfiguration(
            name: "b", path: base.appendingPathComponent("b").path,
            indexDirectory: base.appendingPathComponent("ib").path)
        b.allowInit = allowB
        return ServerConfiguration(vaults: [a, b], defaultVault: nil)
    }

    private func manifest(_ base: URL, _ name: String) -> Bool {
        FileManager.default.fileExists(atPath: base.appendingPathComponent("\(name)/.note62/vault.json").path)
    }

    @Test func onlyTheVaultThatAllowsItIsSetUp() throws {
        let base = URL(fileURLWithPath: NSTemporaryDirectory()).resolvingSymlinksInPath()
            .appendingPathComponent("note62d-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: base) }
        for name in ["a", "b"] {
            try FileManager.default.createDirectory(
                at: base.appendingPathComponent(name), withIntermediateDirectories: true)
        }

        do {
            _ = try NoteServer(configuration: configuration(base: base, allowA: true, allowB: false), log: { _ in })
            Issue.record("A folder that is not a vault and does not allow init must stop the start.")
        } catch let error as ConfigurationError {
            #expect(error.message.contains("[[vaults]] entry"))
        }
        #expect(!manifest(base, "a") && !manifest(base, "b"))

        _ = try NoteServer(configuration: configuration(base: base, allowA: true, allowB: true), log: { _ in })
        #expect(manifest(base, "a") && manifest(base, "b"))
    }
}
