import AgentKit
import Foundation
import MCPKit
import Testing
import VaultKit

@testable import SharedUI

/// A change of the MCP configuration after the session started marks the conversation out of date (#872); a new
/// conversation clears it. The agent is played by a script, nothing real runs.
@MainActor
@Suite struct AgentPanelMCPStaleTests {
    @MainActor final class Servers {
        var list: [ACPMCPServer] = []
    }

    struct Setup {
        let folder: TempFolder
        let session: VaultSession
        let panel: AgentPanelModel
        let servers: Servers
        let events: Events
    }

    @MainActor final class Events {
        var sessions: [Bool] = []
    }

    private static let first = ACPMCPServer.http(
        name: "note62", url: "http://127.0.0.1:1/mcp", headers: ["Authorization": "Bearer placeholder"])
    private static let second = ACPMCPServer.http(
        name: "note62", url: "http://127.0.0.1:2/mcp", headers: ["Authorization": "Bearer placeholder"])

    private func setup(servers initial: [ACPMCPServer]) async throws -> Setup {
        let folder = try TempFolder()
        try folder.write("Garden.md", "# Garden\n")
        let session = try await makeIndexedSession(folder)
        let settings = AgentSettingsModel(store: MemoryAgentSettingsStore(), secrets: InMemorySecretStore([:]))
        settings.addACPAgent(preset: ACPAgentCommand(id: "fake", name: "Fake Agent", executable: "fake-acp"))
        settings.setDefaultAgent("fake")
        let agent = ScriptedACPAgent([[.text("Hi.")], [.text("Again.")]])
        let servers = Servers()
        servers.list = initial
        let panel = AgentPanelModel(
            session: session, settings: settings, acpLauncher: agent.launcher, isSandboxed: false,
            mcpServers: { [servers] _ in servers.list })
        let events = Events()
        panel.acpSessionObserver = { [events] started in events.sessions.append(started) }
        return Setup(folder: folder, session: session, panel: panel, servers: servers, events: events)
    }

    private func finish(_ setup: Setup) {
        setup.panel.shutdown()
        setup.session.stop()
        withExtendedLifetime(setup.folder) {}
    }

    private func ask(_ setup: Setup) async -> Bool {
        setup.panel.draft = "Hello"
        setup.panel.send()
        return await eventually { !setup.panel.isRunning }
    }

    @Test func aChangeAfterTheSessionStartedMarksTheConversationOutOfDate() async throws {
        let setup = try await setup(servers: [Self.first])
        defer { finish(setup) }
        #expect(await ask(setup))
        #expect(setup.panel.mcpConfigurationStale == false)
        setup.servers.list = [Self.second]
        setup.panel.mcpConfigurationChanged()
        #expect(setup.panel.mcpConfigurationStale)
        // Nothing was ended: the session is the same one.
        #expect(setup.panel.hasNoteTools == true)
    }

    @Test func turningTheServerOffAfterTheSessionStartedMarksItOutOfDate() async throws {
        let setup = try await setup(servers: [Self.first])
        defer { finish(setup) }
        #expect(await ask(setup))
        setup.servers.list = []
        setup.panel.mcpConfigurationChanged()
        #expect(setup.panel.mcpConfigurationStale)
    }

    @Test func aChangeBackToWhatTheSessionGotClearsTheMark() async throws {
        let setup = try await setup(servers: [Self.first])
        defer { finish(setup) }
        #expect(await ask(setup))
        setup.servers.list = [Self.second]
        setup.panel.mcpConfigurationChanged()
        setup.servers.list = [Self.first]
        setup.panel.mcpConfigurationChanged()
        #expect(setup.panel.mcpConfigurationStale == false)
    }

    @Test func aNewConversationClearsTheMarkAndTakesTheNewConfiguration() async throws {
        let setup = try await setup(servers: [Self.first])
        defer { finish(setup) }
        #expect(await ask(setup))
        setup.servers.list = [Self.second]
        setup.panel.mcpConfigurationChanged()
        #expect(setup.panel.mcpConfigurationStale)
        setup.panel.newConversation()
        #expect(setup.panel.mcpConfigurationStale == false)
        #expect(await ask(setup))
        #expect(setup.panel.mcpConfigurationStale == false)
        // The new session got the new configuration, so a further notice of the same state marks nothing.
        setup.panel.mcpConfigurationChanged()
        #expect(setup.panel.mcpConfigurationStale == false)
    }

    @Test func withoutARunningConversationNothingIsMarked() async throws {
        let setup = try await setup(servers: [Self.first])
        defer { finish(setup) }
        setup.servers.list = [Self.second]
        setup.panel.mcpConfigurationChanged()
        #expect(setup.panel.mcpConfigurationStale == false)
        #expect(await ask(setup))
        setup.panel.newConversation()
        setup.servers.list = [Self.first]
        setup.panel.mcpConfigurationChanged()
        #expect(setup.panel.mcpConfigurationStale == false)
    }

    @Test func aChangeWhileTheSessionIsBeingCreatedIsNoticedWhenItStarts() async throws {
        let setup = try await setup(servers: [Self.first])
        defer { finish(setup) }
        // The configuration changes after the servers were taken for `session/new` and before the session exists:
        // the first call hands out the old list, the check after the start sees the new one.
        let calls = Servers()
        calls.list = [Self.first]
        let panel = AgentPanelModel(
            session: setup.session, settings: setup.panel.settings,
            acpLauncher: ScriptedACPAgent([[.text("Hi.")]]).launcher,
            isSandboxed: false,
            mcpServers: { [calls] _ in
                defer { calls.list = [Self.second] }
                return calls.list
            })
        defer { panel.shutdown() }
        panel.draft = "Hello"
        panel.send()
        #expect(await eventually { !panel.isRunning })
        #expect(panel.mcpConfigurationStale)
    }

    @Test func theObserverHearsTheSessionStartAndEnd() async throws {
        let setup = try await setup(servers: [Self.first])
        defer { finish(setup) }
        #expect(await ask(setup))
        #expect(setup.events.sessions == [true])
        setup.panel.newConversation()
        #expect(setup.events.sessions == [true, false])
    }

    @Test func theSettingsCountTheRunningSessions() {
        let scratch = TestDefaults("mcp-stale")
        defer { scratch.cleanup() }
        let model = McpServerModel(store: InMemoryMCPTokenStore(), defaults: scratch.defaults)
        #expect(model.agentSessions == 0)
        model.noteAgentSession(started: true)
        model.noteAgentSession(started: true)
        model.noteAgentSession(started: false)
        #expect(model.agentSessions == 1)
        model.noteAgentSession(started: false)
        model.noteAgentSession(started: false)
        #expect(model.agentSessions == 0)
    }
}
