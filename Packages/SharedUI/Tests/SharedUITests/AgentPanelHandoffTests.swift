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
}
