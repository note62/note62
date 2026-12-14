import Foundation
import Testing

@testable import AgentKit
@testable import SharedUI

/// A remote connection that breaks in the middle of an answer, and a replacement agent that cannot load the session:
/// what it is told of the conversation, whichever way the person goes on.
@MainActor
@Suite struct RemoteLostTurnHandoffTests {
    /// Asks "Question", lets the agent say a part of the answer and drops the connection.
    private func lostTurn(_ setup: RemoteSetup, question: String = "Question", part: String = "Partial ") async throws {
        let socket = setup.connector.serve(ScriptedACPAgent([[.text(part), .pause(.seconds(60))]]))
        setup.panel.selectBackend(.remote(setup.agentID))
        setup.panel.draft = question
        setup.panel.send()
        #expect(await eventually { setup.answers == [part] })
        socket.serverDrop()
        #expect(await eventually { !setup.panel.isRunning })
    }

    private func retry(_ setup: RemoteSetup) async throws {
        let failureID = try #require(setup.panel.entries.last?.id)
        #expect(setup.panel.canRetry(failure: failureID))
        setup.panel.retryLastMessage()
        #expect(await eventually { !setup.panel.isRunning })
    }

    /// The text of the prompts of the agent in one string (the context is a block of its own).
    private func said(_ agent: ScriptedACPAgent) -> String { promptTexts(agent).joined(separator: "\n--\n") }

    @Test func tryingAgainSendsTheQuestionOnceAndNotThePartOfTheAnswer() async throws {
        let setup = try await RemoteSetup.make()
        defer { setup.finish() }
        try await lostTurn(setup)
        let second = ScriptedACPAgent([[.text("Done.")]])
        setup.connector.serve(second)
        try await retry(setup)
        let text = said(second)
        #expect(text.components(separatedBy: "Question").count - 1 == 1)
        #expect(!text.contains("Partial"))
        #expect(setup.answers == ["Done."])
    }

    @Test func aNewMessageAfterTheLossGetsTheQuestionAndThePartAsContext() async throws {
        let setup = try await RemoteSetup.make()
        defer { setup.finish() }
        try await lostTurn(setup)
        let second = ScriptedACPAgent([[.text("Done.")]])
        setup.connector.serve(second)
        #expect(await setup.ask("Next"))
        let text = said(second)
        #expect(text.contains("Question"))
        #expect(text.contains("Partial"))
        #expect(text.components(separatedBy: "Next").count - 1 == 1)
    }

    @Test func aSecondLossInARowIsHandledTheSameWay() async throws {
        let setup = try await RemoteSetup.make()
        defer { setup.finish() }
        try await lostTurn(setup)
        let socket = setup.connector.serve(ScriptedACPAgent([[.text("Again "), .pause(.seconds(60))]]))
        let failureID = try #require(setup.panel.entries.last?.id)
        #expect(setup.panel.canRetry(failure: failureID))
        setup.panel.retryLastMessage()
        #expect(await eventually { setup.answers == ["Again "] })
        socket.serverDrop()
        #expect(await eventually { !setup.panel.isRunning })
        let third = ScriptedACPAgent([[.text("Done.")]])
        setup.connector.serve(third)
        try await retry(setup)
        let text = said(third)
        #expect(text.components(separatedBy: "Question").count - 1 == 1)
        #expect(!text.contains("Partial"))
        #expect(!text.contains("Again"))
    }

    @Test func theContextOfEarlierTurnsStaysWhenTheLaterOneIsTriedAgain() async throws {
        let setup = try await RemoteSetup.make()
        defer { setup.finish() }
        let socket = setup.connector.serve(
            ScriptedACPAgent([[.text("First answer.")], [.text("Partial "), .pause(.seconds(60))]]))
        setup.panel.selectBackend(.remote(setup.agentID))
        #expect(await setup.ask("First question"))
        setup.panel.draft = "Second question"
        setup.panel.send()
        #expect(await eventually { setup.answers.last == "Partial " })
        socket.serverDrop()
        #expect(await eventually { !setup.panel.isRunning })
        let next = ScriptedACPAgent([[.text("Done.")]])
        setup.connector.serve(next)
        try await retry(setup)
        let text = said(next)
        #expect(text.contains("First question"))
        #expect(text.contains("First answer."))
        #expect(text.components(separatedBy: "Second question").count - 1 == 1)
        #expect(!text.contains("Partial"))
    }

    @Test func tryingAgainIsNotOfferedAfterSwitchingTheAgentBetweenTheLossAndTheRetry() async throws {
        let setup = try await RemoteSetup.make()
        defer { setup.finish() }
        try await lostTurn(setup)
        let failureID = try #require(setup.panel.entries.last?.id)
        #expect(setup.panel.canRetry(failure: failureID))
        setup.panel.selectBackend(.api)
        #expect(!setup.panel.canRetry(failure: failureID))
        let before = setup.panel.entries.count
        setup.panel.retryLastMessage()
        #expect(setup.panel.entries.count == before)
    }
}
