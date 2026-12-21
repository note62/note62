import AgentKit
import Foundation
import Testing

@testable import SharedUI

/// The agent picker of the panel header and its warning strips (#1041): only the enabled agents, grouped by where they
/// run and named "(local)", "(API)" or "(server)", never "ACP"; switching keeps the conversation and hands it over.
/// The agents are scripts: no process is started, no model is asked.
@MainActor
@Suite struct AgentPanelPickerTests {
    private let acp = AgentPanelACPTests()
    private let anthropicKey = [ProviderKind.anthropic.apiKeyAccount: "test-key"]

    @Test func thePickerGroupsTheEnabledAgentsByWhereTheyRun() async throws {
        let setup = try await acp.setup([], secrets: anthropicKey)
        defer { acp.finish(setup) }
        let sections = setup.panel.pickerSections { _ in true }
        #expect(sections.map(\.group) == [.local, .api])
        #expect(sections[0].choices == [.acp("fake")])
        #expect(sections[1].choices.contains(.provider(.anthropic)))
        #expect(setup.panel.pickerLabel(.acp("fake")) == "Fake Agent (local)")
        #expect(setup.panel.pickerLabel(.provider(.ollama)) == "Ollama (API)")
        let labels = sections.flatMap(\.choices).map(setup.panel.pickerLabel)
        #expect(labels.allSatisfy { !$0.contains("ACP") })
        #expect(AgentPickerGroup.allCases.map(\.title) == ["On this Mac", "Via API", "On the server"])
    }

    @Test func theLabelsAreExactlyTheNameAndOneSuffix() async throws {
        let setup = try await acp.setup([])
        defer { acp.finish(setup) }
        let api = ProviderChoice.allCases.map { setup.panel.pickerLabel(.provider($0)) }
        #expect(api == ["Anthropic (API)", "OpenAI (API)", "Google Gemini (API)", "Ollama (API)"])
        #expect(AgentPickerGroup.local.label("Claude") == "Claude (local)")
        #expect(AgentPickerGroup.server.label("Claude") == "Claude (server)")
    }

    @Test func aSwitchedOffOrMissingAgentIsNotInThePicker() async throws {
        let setup = try await acp.setup([], secrets: anthropicKey)
        defer { acp.finish(setup) }
        // The program is not on this Mac.
        #expect(setup.panel.pickerSections { _ in false }.map(\.group) == [.api])
        setup.settings.setAgent(AgentChoiceKey.acp("fake"), enabled: true)
        setup.settings.setAgent(AgentChoiceKey.api(.anthropic), enabled: false)
        #expect(!setup.panel.pickerSections { _ in true }.flatMap(\.choices).contains(.provider(.anthropic)))
        setup.settings.setAgent(AgentChoiceKey.acp("fake"), enabled: false)
        #expect(!setup.panel.pickerSections { _ in true }.contains { $0.group == .local })
    }

    @Test func theServerAgentsHaveTheirOwnGroup() async throws {
        let setup = try await RemoteSetup.make()
        defer { setup.finish() }
        let sections = setup.panel.pickerSections { _ in false }
        #expect(sections.last?.group == .server)
        #expect(sections.last?.choices == [.remote(setup.agentID)])
        #expect(setup.panel.pickerLabel(.remote(setup.agentID)) == "Server Agent (server)")
    }

    @Test func theHeaderNamesTheAgentWithWhereItRuns() async throws {
        let setup = try await acp.setup([[.text("Hi.")]])
        defer { acp.finish(setup) }
        #expect(await acp.ask(setup, "Hello"))
        #expect(setup.panel.currentChoice == .acp("fake"))
        #expect(setup.panel.currentAgentLabel == "Fake Agent (local)")
    }

    @Test func switchingTheAgentContinuesTheSameConversation() async throws {
        let setup = try await acp.setup([[.text("From the first agent.")]], secrets: anthropicKey)
        defer { acp.finish(setup) }
        setup.panel.startConversation(with: .acp("fake"))
        #expect(await acp.ask(setup, "Hello"))
        let before = setup.panel.entries
        setup.panel.switchAgent(to: .provider(.anthropic))
        #expect(setup.panel.backend == .api)
        #expect(setup.panel.provider == .anthropic)
        // The messages stay, with the divider of the switch, and the new agent gets them as text.
        #expect(Array(setup.panel.entries.prefix(before.count)) == before)
        if case .notice(.switchedTo)? = setup.panel.entries.last?.kind {} else { Issue.record("no divider") }
        #expect(setup.panel.handoff.map(\.text) == ["Hello", "From the first agent."])
        #expect(setup.panel.handoff.map(\.isUser) == [true, false])
    }

    @Test func choosingTheCurrentAgentChangesNothing() async throws {
        let setup = try await acp.setup([[.text("Hi.")]])
        defer { acp.finish(setup) }
        #expect(await acp.ask(setup, "Hello"))
        let before = setup.panel.entries
        setup.panel.switchAgent(to: .acp("fake"))
        #expect(setup.panel.entries == before)
        #expect(setup.panel.handoff.isEmpty)
    }

    @Test func newConversationStartsEmptyWithTheSameAgent() async throws {
        let setup = try await acp.setup([[.text("Hi.")]], secrets: anthropicKey)
        defer { acp.finish(setup) }
        setup.panel.startConversation(with: .acp("fake"))
        #expect(!setup.panel.canStartNewConversation)
        #expect(await acp.ask(setup, "Hello"))
        #expect(setup.panel.canStartNewConversation)
        setup.panel.startNewConversation()
        #expect(setup.panel.entries.isEmpty)
        #expect(setup.panel.backend == .acp("fake"))
        #expect(setup.panel.handoff.isEmpty)
    }

    // MARK: Strips

    @Test func theToolsStripShowsOnlyWithoutTheTools() async throws {
        let server = ACPMCPServer.stdio(name: "note62", command: "/bundle/note62-mcp-bridge")
        let with = try await acp.setup([[.text("Hi.")]], mcp: [server])
        defer { acp.finish(with) }
        #expect(with.panel.noteToolsMissing == nil)
        #expect(await acp.ask(with, "Hello"))
        #expect(with.panel.noteToolsMissing == nil)

        let without = try await acp.setup([[.text("Hi.")]], mcp: [])
        defer { acp.finish(without) }
        #expect(await acp.ask(without, "Hello"))
        #expect(without.panel.noteToolsMissing == .notOffered)
        without.panel.endACPConversation()
        #expect(without.panel.noteToolsMissing == nil)
    }

    @Test func aRefusingAgentIsTheReasonOfTheToolsStrip() async throws {
        let setup = try await acp.setup([[.text("Hi.")]])
        defer { acp.finish(setup) }
        setup.panel.noteToolsRefused = true
        setup.panel.hasNoteTools = false
        #expect(setup.panel.noteToolsMissing == .agentCannotUseThem)
        // A new session forgets it.
        setup.panel.hasNoteTools = nil
        #expect(!setup.panel.noteToolsRefused)
    }

    @Test func theInstructionsStripFollowsTheFileAndTheDismissal() throws {
        let scratch = TestDefaults("agent-instructions-strip")
        defer { scratch.cleanup() }
        let offer = AgentWizardOffer(defaults: scratch.defaults)
        let vault = UUID()
        #expect(!offer.isShown(vaultID: vault, hasRules: true))
        #expect(offer.isShown(vaultID: vault, hasRules: false))
        offer.dismiss(vaultID: vault)
        #expect(!offer.isShown(vaultID: vault, hasRules: false))
        #expect(offer.isShown(vaultID: UUID(), hasRules: false))
    }
}
