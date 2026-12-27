import AgentKit
import Foundation
import Testing

@testable import SharedUI
@testable import SyncKit

/// A remote (server) agent never gets the local Note62 tools (#1088): the client sends it no MCP servers and note62d
/// drops them too, so the panel says it has none, whatever is configured on this Mac. Scripted agents only.
@MainActor
@Suite struct RemoteNoteToolsTests {
    private let local = [ACPMCPServer.stdio(name: "note62", command: "/bundle/note62-mcp-bridge")]

    @Test func aNewRemoteSessionHasNoNoteTools() async throws {
        let servers = local
        let setup = try await RemoteSetup.make(mcpServers: { _ in servers })
        defer { setup.finish() }
        let agent = ScriptedACPAgent([[.text("Hi.")]])
        setup.connector.serve(agent)
        setup.panel.selectBackend(.remote(setup.agentID))
        #expect(await setup.ask("Hello"))
        #expect(setup.panel.hasNoteTools == false)
        #expect(setup.panel.noteToolsMissing == .serverAgent)
        #expect(!setup.panel.mcpConfigurationStale)
    }

    @Test func aResumedRemoteSessionHasNoNoteTools() async throws {
        let servers = local
        let setup = try await RemoteSetup.make(mcpServers: { _ in servers })
        defer { setup.finish() }
        let socket = setup.connector.serve(ScriptedACPAgent([[.text("First answer.")]]))
        setup.panel.selectBackend(.remote(setup.agentID))
        #expect(await setup.ask("First question"))
        socket.serverClose(code: 1_001)
        #expect(await eventually { setup.failures == [.remoteLink(.sessionEnded)] })
        let second = ScriptedACPAgent([[.text("Second answer.")]], loadableSessions: ["scripted-1"])
        setup.connector.serve(second)
        #expect(await setup.ask("Second question"))
        #expect(second.outcomes.contains("load:scripted-1"))
        #expect(setup.panel.hasNoteTools == false)
        #expect(setup.panel.noteToolsMissing == .serverAgent)
    }

    @Test func aServerThatAnnouncesTheNoteToolsGivesThemToTheSession() async throws {
        let servers = local
        let setup = try await RemoteSetup.make(mcpServers: { _ in servers })
        defer { setup.finish() }
        let socket = setup.connector.serve(ScriptedACPAgent([[.text("Hi.")]]), tools: true)
        setup.panel.selectBackend(.remote(setup.agentID))
        #expect(await setup.ask("Hello"))
        #expect(setup.panel.hasNoteTools == true)
        #expect(setup.panel.noteToolsMissing == nil)
        // The next connection asks its own server: one without the tools shows the strip again.
        socket.serverClose(code: 1_001)
        #expect(await eventually { setup.failures == [.remoteLink(.sessionEnded)] })
        setup.connector.serve(ScriptedACPAgent([[.text("Again.")]], loadableSessions: ["scripted-1"]))
        #expect(await setup.ask("Second question"))
        #expect(setup.panel.noteToolsMissing == .serverAgent)
    }
}
