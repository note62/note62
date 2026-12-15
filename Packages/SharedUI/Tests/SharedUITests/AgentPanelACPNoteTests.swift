import AgentKit
import Foundation
import Testing
import VaultKit

@testable import SharedUI

/// A recorded run of an ACP agent (the `session/update` params as they went over the wire, made up, no personal
/// data): the agent says something about itself before the turn, and the answer comes as two messages.
private enum Recording {
    /// Sent before the turn, while the session is being opened.
    static let beforeTurn = [
        #"{"sessionUpdate":"agent_message_chunk","content":{"type":"text","text":"Warning: 3 of 5 skills "}}"#,
        #"{"sessionUpdate":"agent_message_chunk","content":{"type":"text","text":"were left out."}}"#,
    ]
    /// The turn: two messages with their own `messageId`.
    static let turn = [
        #"{"sessionUpdate":"agent_message_chunk","messageId":"m1","content":{"type":"text","text":"Looking."}}"#,
        #"{"sessionUpdate":"agent_message_chunk","messageId":"m2","content":{"type":"text","text":"Two tasks "}}"#,
        #"{"sessionUpdate":"agent_message_chunk","messageId":"m2","content":{"type":"text","text":"are open."}}"#,
    ]

    static func frames(_ lines: [String]) -> [JSONValue] { lines.compactMap { JSONValue.parse(Data($0.utf8)) } }
}

@MainActor
extension AgentPanelACPTests {
    @Test func aMessageOutsideTheTurnIsAMutedNoteApartFromTheAnswer() async throws {
        let setup = try await setup(
            [Recording.frames(Recording.turn).map { .update($0) }], notes: Recording.frames(Recording.beforeTurn))
        defer { finish(setup) }
        #expect(await ask(setup, "What is open?"))

        let kinds = setup.panel.entries.map(\.kind)
        try #require(kinds.count == 4, "\(kinds)")
        #expect(kinds[0] == .user(text: "What is open?", note: nil, selectionCharacters: nil))
        // One note (its two chunks), above the answer, not joined to it.
        #expect(kinds[1] == .agentNote(text: "Warning: 3 of 5 skills were left out."))
        // The messages of the turn are two, each with the text it was sent with.
        #expect(kinds[2] == .assistant(text: "Looking."))
        #expect(kinds[3] == .assistant(text: "Two tasks are open."))
    }

    @Test func chunksOfOneMessageAreOneAnswerWithoutAnyNote() async throws {
        let setup = try await setup([[.text("Warning: this is "), .text("the answer.")]])
        defer { finish(setup) }
        #expect(await ask(setup, "Hi"))
        // Nothing is recognized by its text: what comes in the turn is the answer.
        #expect(setup.panel.entries.map(\.kind).last == .assistant(text: "Warning: this is the answer."))
        #expect(setup.panel.entries.count == 2)
    }

    @Test func aNoteIsNotKeptInTheHistory() async throws {
        let setup = try await setup(
            [[.text("Done.")]], notes: Recording.frames(Recording.beforeTurn))
        defer { finish(setup) }
        #expect(await ask(setup, "Hi"))
        #expect(setup.panel.entries.contains { if case .agentNote = $0.kind { true } else { false } })
        #expect(StoredEntry(AgentChatEntry(id: 1, kind: .agentNote(text: "x"))) == nil)
    }
}
