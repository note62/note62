import AgentKit
import Foundation
import Testing
import VaultKit

@testable import SharedUI

/// A long turn of an ACP agent (thousands of updates): the panel stays consistent and draws a few times a second, not
/// once per update.
@MainActor
@Suite struct AgentPanelLongTurnTests {
    private func run(_ steps: [ScriptedACPAgent.Step]) async throws -> (AgentPanelModel, () -> Void) {
        let folder = try TempFolder()
        let session = try await makeIndexedSession(folder)
        let settings = AgentSettingsModel(store: MemoryAgentSettingsStore(), secrets: InMemorySecretStore([:]))
        settings.addACPAgent(preset: ACPAgentCommand(id: "fake", name: "Fake Agent", executable: "fake-acp"))
        settings.setDefaultAgent("fake")
        let agent = ScriptedACPAgent([steps])
        let panel = AgentPanelModel(
            session: session, settings: settings, acpLauncher: agent.launcher, isSandboxed: false,
            mcpServers: { _ in [] })
        panel.draft = "Work for a long time"
        panel.send()
        let done = await eventually(timeout: 120) { !panel.isRunning && panel.entries.count > 1 }
        #expect(done)
        return (
            panel,
            {
                panel.shutdown()
                session.stop()
                withExtendedLifetime(folder) {}
            }
        )
    }

    @Test func thousandsOfTextAndStepUpdatesAreDrawnInFewBatches() async throws {
        let calls = 1500
        var steps: [ScriptedACPAgent.Step] = []
        for index in 0..<calls {
            steps.append(.text("piece \(index) "))
            steps.append(.toolCall(id: "c\(index)", title: "Read note \(index)", kind: "read", status: "in_progress"))
            steps.append(.toolUpdate(id: "c\(index)", status: "completed", text: nil))
        }
        steps.append(.text("The end."))
        let (panel, finish) = try await run(steps)
        defer { finish() }

        let cards = panel.entries.compactMap { entry -> AgentToolCard? in
            if case .toolCall(let card) = entry.kind { card } else { nil }
        }
        #expect(cards.count == calls)
        #expect(cards.allSatisfy { $0.status == .completed })
        #expect(Set(panel.entries.map(\.id)).count == panel.entries.count)
        // The order of the transcript is the order of the agent: a piece of text, then its call.
        let texts = panel.entries.compactMap { entry -> String? in
            if case .assistant(let text) = entry.kind { text } else { nil }
        }
        #expect(texts.joined().hasSuffix("The end."))
        #expect(texts.joined().contains("piece 0 "))
        #expect(texts.joined().contains("piece \(calls - 1) "))
        // 4500 updates arrived; they were written in a few batches.
        #expect(panel.updateBatches < 450)
        #expect(panel.updateBatches >= 1)
    }

    @Test func updatesThatWaitAreWrittenBeforeTheTurnEnds() async throws {
        let (panel, finish) = try await run([
            .toolCall(id: "a", title: "Read", kind: "read", status: "in_progress"),
            .toolUpdate(id: "a", status: "completed", text: nil), .text("Done."),
        ])
        defer { finish() }
        #expect(panel.pendingUpdates.isEmpty)
        #expect(panel.entries.last?.kind == .assistant(text: "Done."))
    }
}
