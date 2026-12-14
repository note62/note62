import Foundation
import Testing

@testable import AgentKit

/// An agent that floods or ignores the client must not hold the application up (docs/08, "Zaseknutí agenta").
@Suite("ACP flooding and stuck agents", .timeLimit(.minutes(1)))
struct ACPFloodTests {
    private struct Blocking: ACPMessageHandler {
        func handleRequest(method: String, params: JSONValue?) async throws -> JSONValue {
            try await Task.sleep(for: .seconds(3600))
            return .null
        }

        func handleNotification(method: String, params: JSONValue?) async {}
    }

    private let permissionParams: JSONValue = [
        "sessionId": "sess-1", "toolCall": ["toolCallId": "c", "title": "rm -rf", "kind": "execute"],
        "options": [["optionId": "no", "name": "Reject", "kind": "reject_once"]],
    ]

    @Test func requestsOverTheLimitAreAnsweredAtOnceNotQueued() async throws {
        let (clientTransport, agentTransport) = makePipePair()
        let connection = ACPConnection(transport: clientTransport, maxPeerRequests: 4)
        await connection.start(handler: Blocking())
        let agent = FakeAgent(transport: agentTransport, handler: { _, _, _, _ in })
        await agent.start()
        for id in 1...10 {
            await agent.send(["jsonrpc": "2.0", "id": .int(id), "method": "slow", "params": [:]])
        }
        // Four run (and never answer); the other six are refused without waiting for anything.
        await eventually("six refusals") { await agent.responses().count == 6 }
        let answers = await agent.responses()
        #expect(answers.allSatisfy { $0["error"]?["message"]?.stringValue == "Too many requests are running" })
        await connection.close()
    }

    @Test func aFloodOfPermissionRequestsCancelsTheTurnAndIsReportedOnce() async throws {
        let answers = Holder<[JSONValue]>()
        let rig = try await ACPHarness.make(
            permissions: RecordingPermissions { request in .selected(optionID: request.options[0].id) },
            other: { agent, method, id, _ in
                guard method == "session/prompt" else { return }
                var results: [JSONValue] = []
                for _ in 0..<12 {
                    results.append(
                        await agent.call(
                            "session/request_permission",
                            [
                                "sessionId": "sess-1",
                                "toolCall": ["toolCallId": "c", "title": "x", "kind": "execute"],
                                "options": [["optionId": "no", "name": "Reject", "kind": "reject_once"]],
                            ]))
                }
                await answers.set(results)
                await agent.reply(id, ["stopReason": "cancelled"])
            },
            configure: { $0.permissionRequestLimit = 5 })
        let session = try await rig.openSession()
        let reason = try await rig.client.prompt(session: session, [.text("go")])
        #expect(reason == .cancelled)

        let results = try #require(await answers.value)
        let outcomes = results.map { $0["result"]?["outcome"]?["outcome"]?.stringValue }
        #expect(outcomes.prefix(5).allSatisfy { $0 == "selected" })
        #expect(outcomes.dropFirst(5).allSatisfy { $0 == "cancelled" })
        #expect(rig.permissions.requests.count == 5)
        #expect(await rig.agent.requests("session/cancel").count == 1)
        let throttled = await rig.log.events.filter { if case .requestsThrottled = $0 { true } else { false } }
        #expect(throttled.count == 1)
        await rig.client.shutdown()
    }

    @Test func anAgentThatIgnoresTheCancelIsCutOffAfterTheGracePeriod() async throws {
        let rig = try await ACPHarness.make(cancelGrace: .milliseconds(100)) { _, _, _, _ in }
        let session = try await rig.openSession()
        let turn = Task { try await rig.client.prompt(session: session, [.text("go")]) }
        await eventually("prompt at the agent") { await rig.agent.requests("session/prompt").count == 1 }
        let started = ContinuousClock.now
        turn.cancel()
        #expect(try await turn.value == .cancelled)
        #expect(ContinuousClock.now - started < .seconds(3))
        await eventually("the connection ended") { await rig.log.disconnection() != nil }
        #expect(await rig.log.turnEnds() == [.cancelled])
    }

    @Test func aFloodingAgentThatIgnoresTheCancelIsCutOffToo() async throws {
        let rig = try await ACPHarness.make(
            permissions: RecordingPermissions { request in .selected(optionID: request.options[0].id) },
            other: { agent, method, _, _ in
                guard method == "session/prompt" else { return }
                // Asks too often and never answers the prompt, whatever the client says.
                for _ in 0..<8 {
                    _ = await agent.call(
                        "session/request_permission",
                        [
                            "sessionId": "sess-1", "toolCall": ["toolCallId": "c", "title": "x", "kind": "execute"],
                            "options": [["optionId": "no", "name": "Reject", "kind": "reject_once"]],
                        ])
                }
            },
            configure: {
                $0.permissionRequestLimit = 3
                $0.cancelGrace = .milliseconds(100)
            })
        let session = try await rig.openSession()
        let started = ContinuousClock.now
        #expect(try await rig.client.prompt(session: session, [.text("go")]) == .cancelled)
        #expect(ContinuousClock.now - started < .seconds(3))
        await eventually("the connection ended") { await rig.log.disconnection() != nil }
    }

    /// A comparison of an earlier turn that outlived its wait must not stand in for the comparison of a new turn.
    @Test func aStaleComparisonDoesNotHideTheChangesOfTheNextTurn() async throws {
        let rig = try await ACPHarness.make(files: ["Plan.md": "one\n"])
        let session = try await rig.openSession()
        await rig.client.testBeginSettling()
        try await turn(rig, session) { try rig.env.write("Plan.md", "two\n") }
        let change = try #require(await rig.log.settledChanges().last?.first)
        #expect(change.path == "Plan.md")
        await rig.client.shutdown()
    }

    /// The end of the connection waits only `settleTimeout` for the comparison; a slower one is still announced.
    @Test func aComparisonThatOutlivesTheConnectionIsStillAnnounced() async throws {
        let rig = try await ACPHarness.make(configure: { $0.settleTimeout = .milliseconds(50) })
        _ = try await rig.openSession()
        let change = ACPFileChange(path: "Plan.md", kind: .modified, before: "one\n", after: "two\n")
        await rig.client.testBeginSlowSettling(.seconds(1), [change])
        let begin = ContinuousClock.now
        await rig.client.shutdown()
        // Shutdown (and a stopped turn waiting on it) does not wait for the late comparison.
        #expect(ContinuousClock.now - begin < .milliseconds(700))
        await eventually("the late comparison") { await rig.log.settledChanges().count == 1 }
        let events = await rig.log.events
        let ended = events.firstIndex { if case .disconnected = $0 { true } else { false } }
        let settled = events.firstIndex { if case .changesSettled = $0 { true } else { false } }
        #expect(try #require(ended) < #require(settled))
    }

    @Test func anAgentThatAnswersTheCancelKeepsItsConnection() async throws {
        let rig = try await ACPHarness.make(cancelGrace: .milliseconds(300)) { agent, method, id, _ in
            if method == "session/cancel" { return }
            guard method == "session/prompt" else { return }
            try? await Task.sleep(for: .milliseconds(50))
            await agent.reply(id, ["stopReason": "cancelled"])
        }
        let session = try await rig.openSession()
        let turn = Task { try await rig.client.prompt(session: session, [.text("go")]) }
        await eventually("prompt at the agent") { await rig.agent.requests("session/prompt").count == 1 }
        turn.cancel()
        #expect(try await turn.value == .cancelled)
        try await Task.sleep(for: .milliseconds(500))
        #expect(await rig.log.disconnection() == nil)
        await rig.client.shutdown()
    }

    @Test func stoppingDoesNotWaitForTheSnapshotOfTheVault() async throws {
        let work = Task {
            await valueUnlessCancelled { () -> Int in
                Thread.sleep(forTimeInterval: 2)
                return 1
            }
        }
        try await Task.sleep(for: .milliseconds(50))
        let begin = ContinuousClock.now
        work.cancel()
        #expect(await work.value == nil)
        #expect(ContinuousClock.now - begin < .seconds(1))
    }
}

extension ACPClient {
    /// A comparison of the vault that takes `delay` and then finds `changes`.
    func testBeginSlowSettling(_ delay: Duration, _ changes: [ACPFileChange]) {
        settling = Task {
            try? await Task.sleep(for: delay)
            self.announce(changes)
        }
    }
}
