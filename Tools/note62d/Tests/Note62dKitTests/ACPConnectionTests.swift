import Foundation
import HTTPTypes
import Hummingbird
import HummingbirdTesting
import MCPKit
import Testing
import WSClient

@testable import Note62dKit

private let featuresHeader = HTTPField.Name("X-Note62-Features")!

struct ACPAccessTests {
    @Test func theAgentIsOffByDefaultAndTheServerSaysNothingAboutIt() async throws {
        let env = try await Env { configuration in
            configuration.tokens.append(
                AccessToken(name: "agent", secret: acpWriteSecret, permission: .write, scopes: [.acp]))
        }
        try await env.run { client in
            let features = try await client.execute(uri: "/dav/", method: .options, headers: bearer(writeSecret)) {
                $0.headers[featuresHeader]
            }
            #expect(features == "changes, notify, delete-if-empty")
            let status = try await client.execute(
                uri: "/.note62d/acp", method: .get, headers: bearer(acpWriteSecret)
            ) { $0.status }
            #expect(status == .notFound)
        }
        try await env.live { port in
            await #expect(throws: (any Error).self) { try await connectAgent(port: port) { try await drain($0) } }
        }
    }

    @Test func withAnAgentTheServerAnnouncesAcpAndAnswersAPlainRequest() async throws {
        let env = try await Env.withAgent()
        try await env.run { client in
            let features = try await client.execute(uri: "/dav/", method: .options, headers: bearer(writeSecret)) {
                $0.headers[featuresHeader]
            }
            #expect(features == "changes, notify, delete-if-empty, acp")
            let without = try await client.execute(uri: "/.note62d/acp", method: .get) { $0.status }
            #expect(without == .unauthorized)
            let wrong = try await client.execute(
                uri: "/.note62d/acp", method: .get, headers: bearer("wrong-secret-0123456789abcdef")
            ) { $0.status }
            #expect(wrong == .unauthorized)
            // A token for MCP and WebDAV does not open the agent.
            let mcpToken = try await client.execute(uri: "/.note62d/acp", method: .get, headers: bearer(writeSecret)) {
                $0.status
            }
            #expect(mcpToken == .unauthorized)
            let withToken = try await client.execute(
                uri: "/.note62d/acp", method: .get, headers: bearer(acpWriteSecret)
            ) { $0.status }
            #expect(withToken.code == 426)
        }
    }

    @Test(.timeLimit(.minutes(1))) func aRefusedTokenIsClosedWithTheCodeOfTheProtocol() async throws {
        let env = try await Env.withAgent { configuration in
            configuration.tokens.append(
                AccessToken(name: "other", secret: "other-secret-0123456789abcdefgh", permission: .read, scopes: [.acp])
            )
        }
        try await env.live { port in
            // No token and a wrong one: 4401.
            let code1 = try await connectRefused(port: port, token: nil)
            #expect(code1 == 4401)
            let code2 = try await connectRefused(port: port, token: "wrong-secret-0123456789abcdef")
            #expect(code2 == 4401)
            // A token that is valid but not for the agent (the scope is mcp and dav): 4403.
            let code3 = try await connectRefused(port: port, token: writeSecret)
            #expect(code3 == 4403)
            // An agent that the server does not offer, and a name that cannot be one.
            let code4 = try await connectRefused(port: port, agent: "nothing")
            #expect(code4 == 4403)
            let code5 = try await connectRefused(port: port, agent: "bad name!")
            #expect(code5 == 4403)
            // Without the version of the protocol it is not a client of the agent.
            await #expect(throws: (any Error).self) {
                try await connectAgent(port: port, version: nil) { try await drain($0) }
            }
            // The secret in the address is never read.
            let inAddress = try await connectRefused(
                port: port, token: nil, path: "/.note62d/acp?token=\(acpWriteSecret)")
            #expect(inAddress == 4401)
        }
    }

    @Test(.timeLimit(.minutes(1))) func theTokenOfAnotherVaultIsRefused() async throws {
        let env = try await Env.withAgent { configuration in
            let second = VaultConfiguration(
                name: "second", path: configuration.vaultPath + "-second", excludedFolders: [])
            configuration.vaults.append(second)
            configuration.defaultVault = "default"
            for index in configuration.tokens.indices { configuration.tokens[index].vaults = ["default"] }
            configuration.tokens.append(
                AccessToken(
                    name: "second", secret: "second-secret-0123456789abcdefg", permission: .write, vaults: ["second"],
                    scopes: [.acp]))
            try? FileManager.default.createDirectory(atPath: second.path, withIntermediateDirectories: true)
            configuration.allowInit = true
            configuration.acp.agents[0].vaults = nil
        }
        try await env.live { port in
            let code6 = try await connectRefused(port: port, token: "second-secret-0123456789abcdefg")
            #expect(code6 == 4403)
            let reached = await connectedHello(port: port, token: acpWriteSecret, path: "/v/second/.note62d/acp")
            #expect(reached == nil)
        }
    }

    @Test(.timeLimit(.minutes(1))) func theAgentOfAVaultThatIsNotServedIsAnOutage() async throws {
        let env = try await Env.withAgent { configuration in
            let second = VaultConfiguration(name: "second", path: configuration.vaultPath + "-second")
            configuration.vaults.append(second)
            configuration.allowInit = true
            let metadata = second.path + "/.note62"
            try? FileManager.default.createDirectory(atPath: metadata, withIntermediateDirectories: true)
            try? Data("{".utf8).write(to: URL(fileURLWithPath: metadata + "/settings.json"))
            for index in configuration.tokens.indices { configuration.tokens[index].vaults = ["default", "second"] }
        }
        try await env.live { port in
            let code = try await connectRefused(port: port, path: "/v/second/.note62d/acp")
            #expect(code == 1013)
            let unknown = try await connectRefused(port: port, token: nil, path: "/v/second/.note62d/acp")
            #expect(unknown == 4401)
        }
    }

    @Test(.timeLimit(.minutes(1))) func anAgentOfOneVaultIsNotOfferedForAnother() async throws {
        let env = try await Env.withAgent { configuration in
            configuration.acp.agents[0].vaults = ["default"]
            let second = VaultConfiguration(name: "second", path: configuration.vaultPath + "-second")
            configuration.vaults.append(second)
            configuration.allowInit = true
            try? FileManager.default.createDirectory(atPath: second.path, withIntermediateDirectories: true)
            for index in configuration.tokens.indices { configuration.tokens[index].vaults = ["default", "second"] }
        }
        try await env.live { port in
            let code7 = try await connectRefused(port: port, path: "/v/second/.note62d/acp")
            #expect(code7 == 4403)
            let hello = await connectedHello(port: port, token: acpWriteSecret, path: "/v/default/.note62d/acp")
            #expect(hello != nil)
        }
    }

    @Test(.timeLimit(.minutes(1))) func aTokenThatIsRevokedWhileConnectedEndsTheConnection() async throws {
        let folder = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent(
            "tokens-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = folder.appendingPathComponent("tokens.json")
        var hooks = NoteServer.Hooks()
        hooks.registryInterval = 0.05
        hooks.acpRecheck = .milliseconds(100)
        let env = try await Env.withAgent(
            adjust: { $0.tokenStore = store.path }, hooks: hooks)
        let secret = try TokenCommands.add(
            NewToken(name: "revocable", permission: "write", scopes: ["acp"]), store: TokenStore(path: store.path),
            configuration: env.server.configuration)
        try await env.live { port in
            let code = try await connectAgent(port: port, token: secret) { link in
                try await link.begin()
                try await link.open()
                try TokenCommands.revoke(name: "revocable", store: TokenStore(path: store.path))
                // The next message never comes: the server closes the connection.
                try await drain(link)
            }
            #expect(code == 4401)
        }
    }

    /// The first message of a connection that was allowed, nil when it was refused.
    private func connectedHello(port: Int, token: String, path: String) async -> String? {
        let box = LineBox()
        _ = try? await connectRefused(port: port, token: token, path: path) { link in
            if let text = try await link.next() { box.add(text) }
        }
        return box.lines.first
    }
}

struct ACPProtocolTests {
    @Test(.timeLimit(.minutes(1))) func theHelloComesFirstAndTheMessagesGoBothWays() async throws {
        let env = try await Env.withAgent()
        try await env.live { port in
            try await connectAgent(port: port) { link in
                let hello = try await link.next()
                // The server promises nothing about restricting the agent (docs/08, "Plná práva").
                #expect(hello == #"{"event":"hello","protocol":1}"#)
                try await link.send(#"{"event":"configure"}"#)
                let initialized = try await link.request("initialize", #"{"protocolVersion":1}"#)
                #expect(initialized.result?["agentInfo"]?["name"]?.stringValue == "fake")
                // A message with line breaks between its tokens reaches the agent as one line.
                try await link.send(
                    "{\n \"jsonrpc\": \"2.0\",\n \"id\": 7,\n \"method\": \"ping\",\n \"params\": {}\n}")
                let created = try await link.request("session/new", #"{"cwd":"/","mcpServers":[]}"#)
                #expect(created.result?["sessionId"]?.stringValue == "s1")
                let answer = try await link.prompt("list")
                #expect(answer.contains("Plán.md"))
            }
        }
    }

    @Test(.timeLimit(.minutes(1))) func theWorkingFolderIsAlwaysTheCopyAndTheClientStartsNoServers() async throws {
        let env = try await Env.withAgent()
        try await env.live { port in
            try await connectAgent(port: port) { link in
                try await link.begin(permission: "read")
                try await link.request("initialize", #"{"protocolVersion":1}"#)
                let hostile =
                    #"{"cwd":"/etc","mcpServers":[{"name":"x","command":"/bin/sh","args":[],"env":[]}],"additionalDirectories":["/"]}"#
                let created = try await link.request("session/new", hostile)
                let cwd = created.result?["_meta"]?["cwd"]?.stringValue ?? ""
                #expect(cwd.hasSuffix("/workspace"))
                #expect(cwd.hasPrefix(env.workFolder.path) || cwd.contains(ACPWorkingCopy.folderPrefix))
                #expect(!cwd.contains(env.root.path))
                #expect(created.result?["_meta"]?["mcpServers"]?.stringValue == "[]")
            }
        }
    }

    @Test(.timeLimit(.minutes(1))) func configureIsRequiredFirstAndNeverReachesTheAgent() async throws {
        let env = try await Env.withAgent()
        try await env.live { port in
            // A message of ACP before `configure`.
            let early = try await connectAgent(port: port) { link in
                _ = try await link.next()
                try await link.send(#"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{}}"#)
                try await drain(link)
            }
            #expect(early == 1008)
            // A `configure` that is not valid: not JSON, another event, a list of events that is not a list.
            for configure in [
                #"{"event":"configure","events":"conflict"}"#,
                #"{"event":"hello"}"#,
                #"{"permission":"read"}"#,
                "not json",
            ] {
                let code = try await connectAgent(port: port) { link in
                    _ = try await link.next()
                    try await link.send(configure)
                    try await drain(link)
                }
                #expect(code == 1008)
            }
            // A second `configure` is an event for the server and is never given to the agent.
            let second = try await connectAgent(port: port) { link in
                try await link.begin(permission: "read")
                try await link.send(#"{"event":"configure","permission":"write","excludedFolders":[]}"#)
                try await drain(link)
            }
            #expect(second == 1008)
        }
    }

    @Test(.timeLimit(.minutes(1))) func anOlderClientWithALevelAndFoldersIsNotRefused() async throws {
        let env = try await Env.withAgent()
        try await env.live { port in
            try await connectAgent(port: port) { link in
                // Also what is not valid for an older server (a level that does not exist, a folder that leaves the
                // vault) is not looked at: the fields are ignored.
                try await link.begin(permission: "root", excluded: ["../x", "Private"])
                let initialized = try await link.request("initialize", #"{"protocolVersion":1}"#)
                #expect(initialized.result?["agentInfo"]?["name"]?.stringValue == "fake")
            }
        }
    }

    @Test(.timeLimit(.minutes(1))) func aClientThatNeverConfiguresIsClosed() async throws {
        let env = try await Env.withAgent { $0.acp.configureTimeout = 0.3 }
        try await env.live { port in
            let code = try await connectAgent(port: port) { link in
                _ = try await link.next()
                try await drain(link)
            }
            #expect(code == 1008)
        }
        #expect(env.workingCopies.isEmpty)
    }

    @Test(.timeLimit(.minutes(1))) func aMessageAboveTheLimitEndsTheConnection() async throws {
        let env = try await Env.withAgent()
        try await env.live { port in
            let code = try await connectAgent(port: port) { link in
                try await link.begin(permission: "read")
                let big = String(repeating: "x", count: ACPConfiguration.maxMessageBytes + 1)
                try await link.send(#"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"x":""# + big + #""}}"#)
                try await drain(link)
            }
            #expect(code == 1009)
        }
        try await env.sessionsEnded()
    }

    @Test(.timeLimit(.minutes(1))) func tooManyConnectionsAreClosedWith4429() async throws {
        let env = try await Env.withAgent { $0.acp.connectionsPerToken = 2 }
        try await env.live { port in
            let third = try await connectAgent(port: port) { first in
                try await first.begin(permission: "read")
                try await connectAgent(port: port) { second in
                    try await second.begin(permission: "read")
                    let refused = try await connectRefused(port: port)
                    #expect(refused == 4429)
                }
            }
            _ = third
            // The places are given back: a new connection works again.
            // Every attempt is bounded: a connection that is accepted but whose first frame the client library lost
            // would otherwise wait for it until the time limit of the whole test.
            try await eventually(seconds: 20, "the places were not given back") {
                try await withThrowingTaskGroup(of: Bool.self) { group in
                    group.addTask {
                        let hello = LineBox()
                        try await connectAgent(port: port) { link in
                            if let text = try await link.next() { hello.add(text) }
                        }
                        return hello.lines.count == 1
                    }
                    group.addTask {
                        try await Task.sleep(for: .seconds(5))
                        return false
                    }
                    defer { group.cancelAll() }
                    return try await group.next() ?? false
                }
            }
        }
    }

    @Test(.timeLimit(.minutes(1))) func theLimitOfAllConnectionsHoldsAcrossTokens() async throws {
        let env = try await Env.withAgent { $0.acp.connections = 1 }
        try await env.live { port in
            try await connectAgent(port: port) { first in
                try await first.begin(permission: "read")
                let refused = try await connectRefused(port: port, token: acpReadSecret)
                #expect(refused == 4429)
            }
        }
    }
}
