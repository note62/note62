import AgentKit
import Foundation
import Testing
import VaultKit

@testable import SharedUI

/// What the agent switched to gets of the conversation so far.
@MainActor
extension AgentPanelACPTests {
    @Test func theAgentSwitchedToGetsTheEarlierConversationWithItsFirstMessage() async throws {
        let setup = try await setup([[.text("Second answer.")]])
        defer { finish(setup) }
        // What was said with the direct API before the switch.
        setup.panel.selectBackend(.api)
        setup.panel.append(.user(text: "Hello", note: nil, selectionCharacters: nil))
        setup.panel.append(.assistant(text: "First answer."))
        setup.panel.selectBackend(.acp("fake"))
        #expect(await ask(setup, "More"))
        let prompts = setup.agent.messages.filter { $0["method"]?.stringValue == "session/prompt" }
        let blocks = prompts.last?["params"]?["prompt"]?.arrayValue ?? []
        let texts = blocks.compactMap { $0["text"]?.stringValue }
        #expect(texts.first?.contains("User: Hello") == true)
        #expect(texts.first?.contains("Assistant: First answer.") == true)
        #expect(texts.contains("More"))
    }

    @Test func theEarlierConversationIsSentAgainWhenTheFirstPromptFails() async throws {
        let setup = try await setup([[.fail(code: -32000, message: "Authentication required")], [.text("Fine.")]])
        defer { finish(setup) }
        setup.panel.selectBackend(.api)
        setup.panel.append(.user(text: "Hello", note: nil, selectionCharacters: nil))
        setup.panel.append(.assistant(text: "First answer."))
        setup.panel.selectBackend(.acp("fake"))
        #expect(await ask(setup, "More"))
        #expect(!setup.panel.handoff.isEmpty)
        #expect(await ask(setup, "Again"))
        #expect(setup.panel.handoff.isEmpty)
        let prompts = setup.agent.messages.filter { $0["method"]?.stringValue == "session/prompt" }
        let texts = (prompts.last?["params"]?["prompt"]?.arrayValue ?? []).compactMap { $0["text"]?.stringValue }
        #expect(texts.first?.contains("Assistant: First answer.") == true)
        #expect(texts.contains("Again"))
    }

    @Test func theEarlierConversationIsMergedAndCutToTheLimit() {
        let entries: [AgentChatEntry] = [
            AgentChatEntry(id: 1, kind: .user(text: "One", note: nil, selectionCharacters: nil)),
            AgentChatEntry(id: 2, kind: .assistant(text: "A")),
            AgentChatEntry(id: 3, kind: .assistant(text: "B")),
            AgentChatEntry(id: 4, kind: .user(text: "Two", note: nil, selectionCharacters: nil)),
            AgentChatEntry(id: 5, kind: .assistant(text: String(repeating: "x", count: 50))),
        ]
        let all = AgentPanelModel.handoffTurns(of: entries)
        #expect(all.map(\.isUser) == [true, false, true, false])
        #expect(all[1].text == "A\n\nB")
        // A tight limit keeps the newest text and still begins with a message of the person.
        let cut = AgentPanelModel.handoffTurns(of: entries, limit: 54)
        #expect(cut.first?.isUser == true)
        #expect(cut.last?.text.count == 50)
        #expect(cut.map(\.text).joined().count <= 54)
    }

    @Test func aChangeOfTheExcludedFoldersEndsAConversationThatWasHandedOver() async throws {
        let setup = try await setup([])
        defer { finish(setup) }
        setup.panel.append(.user(text: "Hello", note: nil, selectionCharacters: nil))
        setup.panel.append(.assistant(text: "Answer"))
        setup.panel.selectBackend(.api)
        #expect(!setup.panel.entries.isEmpty)

        setup.settings.addExcludedFolder("Secret")
        setup.panel.applySettings()
        #expect(setup.panel.handoff.isEmpty)
        #expect(setup.panel.entries.count == 1)
        #expect(setup.panel.entries.last?.kind == .notice(.foldersChanged))
    }

    @Test func aPendingQuestionOfTheOldAgentIsCancelledWhenTheAgentIsSwitched() async throws {
        let setup = try await setup([])
        defer { finish(setup) }
        let card = AgentPermissionCard(
            id: UUID(), title: "Run", kind: .execute, options: [], state: .pending)
        setup.panel.append(.permission(card))
        setup.panel.selectBackend(.api)
        let cancelled = setup.panel.entries.contains {
            if case .permission(let card) = $0.kind { card.state == .cancelled } else { false }
        }
        #expect(cancelled)
    }

    @Test func theCardsOfTheAgentBeforeASwitchAreNotTouchedByTheNextOne() async throws {
        let setup = try await setup([[.toolCall(id: "t1", title: "New call", kind: "read", status: "completed")]])
        defer { finish(setup) }
        let old = AgentToolCard(id: "t1", title: "Old call", kind: .read, status: .completed, detail: nil, paths: [])
        setup.panel.append(.toolCall(old))
        setup.panel.selectBackend(.api)
        setup.panel.selectBackend(.acp("fake"))
        #expect(await ask(setup, "Go"))
        let titles = setup.panel.entries.compactMap { entry -> String? in
            if case .toolCall(let card) = entry.kind { card.title } else { nil }
        }
        #expect(titles == ["Old call", "New call"])
    }

    @Test func aLongLastAnswerDoesNotEmptyTheHistory() {
        let entries: [AgentChatEntry] = [
            AgentChatEntry(id: 1, kind: .user(text: "Question", note: nil, selectionCharacters: nil)),
            AgentChatEntry(id: 2, kind: .assistant(text: String(repeating: "y", count: 500))),
        ]
        let turns = AgentPanelModel.handoffTurns(of: entries, limit: 100)
        #expect(turns.map(\.isUser) == [true, false])
        #expect(turns.map(\.text).joined().count <= 100)
        #expect(turns.first?.text == "Question")
    }
}
