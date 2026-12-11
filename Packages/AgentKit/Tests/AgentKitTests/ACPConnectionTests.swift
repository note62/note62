import Foundation
import Testing

@testable import AgentKit

actor Holder<Value: Sendable> {
    private(set) var value: Value?
    func set(_ newValue: Value) { value = newValue }
}

/// A handler for the requests of the peer: "slow" waits, "fail" answers with an error, the rest is echoed.
private struct EchoHandler: ACPMessageHandler {
    let notifications: Holder<[String]>

    func handleRequest(method: String, params: JSONValue?) async throws -> JSONValue {
        switch method {
        case "slow":
            try await Task.sleep(for: .milliseconds(params?["ms"]?.intValue ?? 100))
            return ["method": "slow"]
        case "fail":
            throw ACPError.rpc(code: -32000, message: "Failed on purpose", data: ["why": "test"])
        case "crash":
            struct Boom: Error {}
            throw Boom()
        default:
            return params ?? .null
        }
    }

    func handleNotification(method: String, params: JSONValue?) async {
        await notifications.set((await notifications.value ?? []) + [method])
    }
}

private struct ConnectionRig {
    let connection: ACPConnection
    let agent: FakeAgent
    let notifications: Holder<[String]>
}

private func makeConnection(diagnostics: Holder<[String]>? = nil) async -> ConnectionRig {
    let (clientTransport, agentTransport) = makePipePair()
    let notifications = Holder<[String]>()
    let connection = ACPConnection(transport: clientTransport) { text in
        if let diagnostics { Task { await diagnostics.set((await diagnostics.value ?? []) + [text]) } }
    }
    await connection.start(handler: EchoHandler(notifications: notifications))
    let agent = FakeAgent(
        transport: agentTransport,
        handler: { agent, method, id, params in
            switch method {
            case "echo":
                try? await Task.sleep(for: .milliseconds(params["delay"]?.intValue ?? 0))
                await agent.reply(id, ["n": params["n"] ?? .null])
            case "error":
                await agent.replyError(id, code: -32001, "Nope")
            default:
                break
            }
        })
    await agent.start()
    return ConnectionRig(connection: connection, agent: agent, notifications: notifications)
}

@Suite("ACP connection")
struct ACPConnectionTests {
    @Test func concurrentRequestsFindTheirResponses() async throws {
        let rig = await makeConnection()
        let connection = rig.connection
        // The agent answers the slowest first, so the responses arrive in reverse order.
        async let first = connection.request("echo", ["n": 1, "delay": 150])
        async let second = connection.request("echo", ["n": 2, "delay": 50])
        async let third = connection.request("echo", ["n": 3, "delay": 100])
        let results = try await [first, second, third]
        #expect(results.map { $0["n"]?.intValue } == [1, 2, 3])
        await connection.close()
    }

    @Test func errorResponseThrowsRPCError() async throws {
        let rig = await makeConnection()
        let connection = rig.connection
        do {
            _ = try await connection.request("error")
            Issue.record("expected an error")
        } catch let error as ACPError {
            #expect(error == .rpc(code: -32001, message: "Nope"))
        }
        await connection.close()
    }

    @Test func cancellingARequestDropsTheLateResponse() async throws {
        let diagnostics = Holder<[String]>()
        let rig = await makeConnection(diagnostics: diagnostics)
        let connection = rig.connection
        let task = Task { try await connection.request("echo", ["n": 1, "delay": 200]) }
        try await Task.sleep(for: .milliseconds(50))
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        // The connection still works and the late response is ignored.
        let next = try await connection.request("echo", ["n": 2])
        #expect(next["n"]?.intValue == 2)
        await eventually("diagnostic about the late response") {
            (await diagnostics.value ?? []).contains { $0.contains("unknown or abandoned") }
        }
        await connection.close()
    }

    @Test func requestsOfThePeerRunConcurrently() async throws {
        let rig = await makeConnection()
        let (connection, agent) = (rig.connection, rig.agent)
        _ = connection
        async let slow = agent.call("slow", ["ms": 300])
        try await Task.sleep(for: .milliseconds(30))
        let fast = await agent.call("fast", ["x": 1])
        #expect(fast["result"]?["x"]?.intValue == 1)
        // The fast answer is ahead of the slow one.
        #expect(await agent.responses().count == 1)
        let slowResponse = await slow
        #expect(slowResponse["result"]?["method"]?.stringValue == "slow")
        await connection.close()
    }

    @Test func handlerErrorsBecomeErrorResponses() async throws {
        let rig = await makeConnection()
        let (connection, agent) = (rig.connection, rig.agent)
        let failed = await agent.call("fail", [:])
        #expect(failed["error"]?["code"]?.intValue == -32000)
        #expect(failed["error"]?["message"]?.stringValue == "Failed on purpose")
        #expect(failed["error"]?["data"]?["why"]?.stringValue == "test")
        // An unexpected error does not leak its details.
        let crashed = await agent.call("crash", [:])
        #expect(crashed["error"]?["code"]?.intValue == ACPErrorCode.internalError)
        #expect(crashed["error"]?["message"]?.stringValue == "Internal error")
        await connection.close()
    }

    @Test func notificationsArriveInOrder() async throws {
        let rig = await makeConnection()
        let (connection, agent, notifications) = (rig.connection, rig.agent, rig.notifications)
        for index in 0..<50 { await agent.notify("n\(index)", [:]) }
        await eventually("all notifications") { (await notifications.value ?? []).count == 50 }
        #expect(await notifications.value == (0..<50).map { "n\($0)" })
        await connection.close()
    }

    @Test func notificationsAreSentInOrder() async throws {
        let rig = await makeConnection()
        let (connection, agent) = (rig.connection, rig.agent)
        for index in 0..<50 { try await connection.notify("m\(index)", ["i": .int(index)]) }
        await eventually("all notifications at the agent") { await agent.received.count == 50 }
        #expect(await agent.received.compactMap { $0["method"]?.stringValue } == (0..<50).map { "m\($0)" })
        await connection.close()
    }

    @Test func endOfTheStreamFailsWaitingRequests() async throws {
        let rig = await makeConnection()
        let (connection, agent) = (rig.connection, rig.agent)
        let task = Task { try await connection.request("never", [:]) }
        try await Task.sleep(for: .milliseconds(50))
        await agent.crash()
        do {
            _ = try await task.value
            Issue.record("expected a disconnect")
        } catch let error as ACPError {
            if case .disconnected = error {} else { Issue.record("wrong error \(error)") }
        }
        #expect(await connection.closeReason != nil)
        await #expect(throws: ACPError.self) { try await connection.request("again") }
    }

    @Test func aResponseBeforeTheEndOfTheStreamIsDelivered() async throws {
        let rig = await makeConnection()
        let (connection, agent) = (rig.connection, rig.agent)
        let task = Task { try await connection.request("echo", ["n": 7]) }
        // The agent answers and exits at once.
        await eventually("request at the agent") { await agent.requests("echo").count == 1 }
        await agent.reply(.int(1), ["n": 7])
        await agent.crash()
        #expect(try await task.value["n"]?.intValue == 7)
    }

    @Test func closeEndsTheConnectionOnce() async throws {
        let closed = Holder<Int>()
        let (clientTransport, _) = makePipePair()
        let connection = ACPConnection(transport: clientTransport)
        await connection.start(
            handler: EchoHandler(notifications: Holder<[String]>()),
            onClose: { _ in Task { await closed.set((await closed.value ?? 0) + 1) } })
        await connection.close()
        await connection.close()
        await eventually("close callback") { await closed.value == 1 }
        try? await Task.sleep(for: .milliseconds(50))
        #expect(await closed.value == 1)
    }
}

@Suite("Line framing")
struct LineFramerTests {
    @Test func splitsLinesAcrossChunks() throws {
        var framer = LineFramer(maxLineBytes: 100)
        #expect(
            try framer.append(Data("{\"a\":1}\n{\"b\"".utf8)).map { utf8($0) } == [
                "{\"a\":1}"
            ])
        #expect(try framer.append(Data(":2}".utf8)).isEmpty)
        #expect(try framer.append(Data("\n".utf8)).map { utf8($0) } == ["{\"b\":2}"])
        #expect(framer.finish() == nil)
    }

    @Test func skipsEmptyLinesAndRemovesCarriageReturns() throws {
        var framer = LineFramer(maxLineBytes: 100)
        let lines = try framer.append(Data("a\r\n\n\r\nb\n".utf8)).map { utf8($0) }
        #expect(lines == ["a", "b"])
    }

    @Test func finishReturnsTheUnterminatedLine() throws {
        var framer = LineFramer(maxLineBytes: 100)
        _ = try framer.append(Data("last".utf8))
        #expect(framer.finish().map { utf8($0) } == "last")
    }

    @Test func rejectsTooLongLines() throws {
        var framer = LineFramer(maxLineBytes: 10)
        #expect(throws: ACPError.lineTooLong(10)) { try framer.append(Data("0123456789ab".utf8)) }
        var other = LineFramer(maxLineBytes: 10)
        #expect(throws: ACPError.lineTooLong(10)) { try other.append(Data("0123456789ab\n".utf8)) }
    }

    @Test func manySmallChunksAreLinear() throws {
        var framer = LineFramer(maxLineBytes: 1_000_000)
        var count = 0
        for _ in 0..<2_000 {
            count += try framer.append(Data(repeating: 0x61, count: 100)).count
        }
        count += try framer.append(Data("\n".utf8)).count
        #expect(count == 1)
    }
}
