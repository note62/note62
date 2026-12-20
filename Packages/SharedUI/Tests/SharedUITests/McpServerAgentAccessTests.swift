import AgentKit
import Foundation
import MCPKit
import Testing
import VaultKit

@testable import SharedUI

private typealias JSONValue = MCPKit.JSONValue

/// #909: the agent of the app gets the tools of Note62 whatever the switch for external programs says; the switch only
/// opens the shared token to the programs outside the app. The agent is played by a script, nothing real runs.
@MainActor
@Suite(.serialized) struct McpServerAgentAccessTests {
    private let scratch = TestDefaults("note62-mcp-agent-access")

    private func makeModel(store: InMemoryMCPTokenStore = InMemoryMCPTokenStore()) throws -> McpServerModel {
        let probe = LocalMCPServer(token: "probe", port: 0)
        let port = try probe.start()
        probe.stop()
        scratch.defaults.set(Int(port), forKey: McpServerModel.portKey)
        return McpServerModel(store: store, defaults: scratch.defaults)
    }

    private static var http: ACPAgentCapabilities {
        var capabilities = ACPAgentCapabilities()
        capabilities.mcpHTTP = true
        return capabilities
    }

    private enum Missing: Error { case server }

    /// The address and the token an agent was given in `session/new`.
    private func handedOver(_ servers: [ACPMCPServer]) throws -> (url: URL, token: String) {
        guard case .http(_, let url, let headers)? = servers.first, servers.count == 1,
            let header = headers["Authorization"], let address = URL(string: url)
        else { throw Missing.server }
        return (address, String(header.dropFirst("Bearer ".count)))
    }

    private func status(_ url: URL, token: String) async throws -> Int {
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        let message: JSONValue = [
            "jsonrpc": "2.0", "id": 1, "method": "tools/list",
            "params": [
                "_meta": [
                    "io.modelcontextprotocol/protocolVersion": "2026-07-28",
                    "io.modelcontextprotocol/clientCapabilities": [:],
                ]
            ],
        ]
        request.httpBody = message.serialized()
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        let (_, response) = try await URLSession.shared.data(for: request)
        return (response as? HTTPURLResponse)?.statusCode ?? 0
    }

    @Test func aNewSessionGetsTheToolsWithTheSwitchOff() async throws {
        let folder = try TempFolder()
        try folder.write("A.md", "# A\n")
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        // A shared token from an earlier run is in the store, but the switch is off.
        let store = InMemoryMCPTokenStore()
        try store.setToken("shared-token-of-an-earlier-run")
        let model = try makeModel(store: store)
        defer { model.revokeScope(for: session) }
        model.startIfEnabled()
        model.attach(session: session, owner: NSObject())
        #expect(!model.isEnabled)

        let given = try handedOver(model.acpServers(for: session, capabilities: Self.http))
        #expect(given.url.host == "127.0.0.1")
        #expect(try await status(given.url, token: given.token) == 200)
        // The shared token stays refused, and the settings show nothing for the external programs.
        #expect(try await status(given.url, token: "shared-token-of-an-earlier-run") == 401)
        #expect(model.state == .off)
        #expect(model.serverDescription == nil)
        #expect(model.clientConfiguration(for: .claudeCode) == nil)
    }

    @Test func thePanelHandsTheServerToTheAgentWithTheSwitchOff() async throws {
        let folder = try TempFolder()
        try folder.write("A.md", "# A\n")
        let session = try await makeIndexedSession(folder)
        let model = try makeModel()
        model.attach(session: session, owner: NSObject())
        let settings = AgentSettingsModel(store: MemoryAgentSettingsStore(), secrets: InMemorySecretStore([:]))
        settings.addACPAgent(preset: ACPAgentCommand(id: "fake", name: "Fake Agent", executable: "fake-acp"))
        settings.setDefaultAgent("fake")
        let agent = ScriptedACPAgent([[.text("Hi.")]])
        let panel = model.track(
            AgentPanelModel(
                session: session, settings: settings, acpLauncher: agent.launcher, isSandboxed: false,
                mcpServers: { [model] in model.acpServers(for: session, capabilities: $0) }))
        defer {
            panel.shutdown()
            model.revokeScope(for: session)
            session.stop()
        }
        panel.draft = "Hello"
        panel.send()
        #expect(await eventually { !panel.isRunning })
        #expect(panel.hasNoteTools == true)
        let entry = try #require(agent.mcpServers.first)
        #expect(entry["name"]?.stringValue == "note62")
        #expect(entry["url"]?.stringValue?.hasPrefix("http://127.0.0.1:") == true)

        // Switching the access of external programs on and off changes nothing the session got.
        let revision = model.configurationRevision
        model.setEnabled(true)
        panel.mcpConfigurationChanged()
        #expect(!panel.mcpConfigurationStale)
        model.setEnabled(false)
        panel.mcpConfigurationChanged()
        #expect(!panel.mcpConfigurationStale)
        #expect(model.configurationRevision == revision)
    }

    @Test func theSwitchForExternalProgramsLeavesTheTokenOfTheSessionAlone() async throws {
        let folder = try TempFolder()
        try folder.write("A.md", "# A\n")
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        let model = try makeModel()
        defer { model.revokeScope(for: session) }
        model.attach(session: session, owner: NSObject())
        let given = try handedOver(model.acpServers(for: session, capabilities: Self.http))

        model.setEnabled(true)
        let shared = try #require(model.token)
        #expect(shared != given.token)
        #expect(try await status(given.url, token: shared) == 200)
        #expect(try await status(given.url, token: given.token) == 200)
        // The same session keeps the same token: nothing a new conversation would get differs.
        #expect(try handedOver(model.acpServers(for: session, capabilities: Self.http)).token == given.token)

        model.setEnabled(false)
        #expect(try await status(given.url, token: shared) == 401)
        #expect(try await status(given.url, token: given.token) == 200)
        #expect(try handedOver(model.acpServers(for: session, capabilities: Self.http)).token == given.token)
    }

    @Test func theTokenOfTheSessionStillEndsWithTheSwitchOff() async throws {
        let folder = try TempFolder()
        try folder.write("A.md", "# A\n")
        let session = try await makeIndexedSession(folder)
        let model = try makeModel()
        model.attach(session: session, owner: NSObject())

        // The panel goes away: the token ends, the next session gets a new one.
        let first = try handedOver(model.acpServers(for: session, capabilities: Self.http))
        model.revokeScope(for: session)
        let second = try handedOver(model.acpServers(for: session, capabilities: Self.http))
        #expect(second.token != first.token)
        #expect(try await status(second.url, token: first.token) == 401)
        #expect(try await status(second.url, token: second.token) == 200)

        // A new token of the server ends it too.
        model.regenerateToken()
        let third = try handedOver(model.acpServers(for: session, capabilities: Self.http))
        #expect(third.token != second.token)
        #expect(try await status(third.url, token: second.token) == 401)
        #expect(try await status(third.url, token: third.token) == 200)

        // The vault closes: its token ends, and with no agent left the port closes.
        session.stop()
        model.detach(owner: NSObject())
        try await Task.sleep(for: .milliseconds(300))
        var refused = false
        do { _ = try await status(third.url, token: third.token) } catch { refused = true }
        #expect(refused)
        #expect(model.acpServers(for: session, capabilities: Self.http).isEmpty)
    }
}
