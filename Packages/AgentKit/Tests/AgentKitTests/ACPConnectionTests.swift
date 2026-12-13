import Foundation
import Synchronization
import Testing

@testable import AgentKit

actor Holder<Value: Sendable> {
    private(set) var value: Value?
    func set(_ newValue: Value) { value = newValue }
}

/// Holds back whoever waits until the test opens it, so the order of events does not depend on timing.
actor Gate {
    private var isOpen = false
    private var waiters: [UUID: CheckedContinuation<Void, Never>] = [:]

    /// How many tasks wait for the gate right now.
    var waiting: Int { waiters.count }

    func wait() async {
        if isOpen { return }
        let id = UUID()
        await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                if isOpen || Task.isCancelled {
                    continuation.resume()
                } else {
                    waiters[id] = continuation
                }
            }
        } onCancel: {
            Task { await self.release(id) }
        }
    }

    private func release(_ id: UUID) { waiters.removeValue(forKey: id)?.resume() }

    func open() {
        isOpen = true
        let released = waiters
        waiters = [:]
        for waiter in released.values { waiter.resume() }
    }
}

/// A handler for the requests of the peer: "slow" waits for the gate, "fail" answers with an error, the rest is echoed.
private struct EchoHandler: ACPMessageHandler {
    let notifications: Holder<[String]>
    let slowGate: Gate

    func handleRequest(method: String, params: JSONValue?) async throws -> JSONValue {
        switch method {
        case "slow":
            await slowGate.wait()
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
    let slowGate: Gate
}

private func makeConnection(diagnostics: Holder<[String]>? = nil) async -> ConnectionRig {
    let (clientTransport, agentTransport) = makePipePair()
    let notifications = Holder<[String]>()
    let connection = ACPConnection(transport: clientTransport) { text in
        if let diagnostics { Task { await diagnostics.set((await diagnostics.value ?? []) + [text]) } }
    }
    let slowGate = Gate()
    await connection.start(handler: EchoHandler(notifications: notifications, slowGate: slowGate))
    let agent = FakeAgent(
        transport: agentTransport,
        handler: { agent, method, id, params in
            switch method {
            case "echo":
                try? await Task.sleep(for: .milliseconds(params["delay"]?.intValue ?? 0))
                await agent.reply(id, ["n": params["n"] ?? .null])
            case "error":
                await agent.replyError(id, code: -32001, "Nope")
            case "hold":
                // Never answers by itself: the test replies when it wants to.
                break
            default:
                break
            }
        })
    await agent.start()
    return ConnectionRig(connection: connection, agent: agent, notifications: notifications, slowGate: slowGate)
}

@Suite("ACP connection", .timeLimit(.minutes(1)))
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
        let task = Task { try await connection.request("hold") }
        // Cancel only once the request has left, so there is a response to arrive late.
        await eventually("request at the agent") { await rig.agent.requests("hold").count == 1 }
        task.cancel()
        // The request throws only after it was abandoned, so the response below is surely late.
        await #expect(throws: CancellationError.self) { try await task.value }
        let heldID = await rig.agent.requests("hold").first?["id"]
        await rig.agent.reply(heldID, ["late": true])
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
        async let slow = agent.call("slow", ["x": 0])
        // The slow request is under way once the handler of the peer holds it; the gate keeps it there.
        await eventually("slow request at the handler") { await rig.slowGate.waiting == 1 }
        async let fast = agent.call("fast", ["x": 1])
        // The fast answer is ahead of the slow one; if the peer were served one by one, this fails instead of hanging.
        await eventually("the fast response") { await agent.responses().count == 1 }
        let first = await agent.responses().first
        #expect(first?["result"]?["x"]?.intValue == 1)
        await rig.slowGate.open()
        let fastResponse = await fast
        #expect(fastResponse["result"]?["x"]?.intValue == 1)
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
        await eventually("request at the agent") { await agent.requests("never").count == 1 }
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
        let value = try await task.value
        #expect(value["n"]?.intValue == 7)
    }

    @Test func closeEndsTheConnectionOnce() async throws {
        let closed = Mutex(0)
        let (clientTransport, _) = makePipePair()
        let connection = ACPConnection(transport: clientTransport)
        await connection.start(
            handler: EchoHandler(notifications: Holder<[String]>(), slowGate: Gate()),
            onClose: { _ in closed.withLock { $0 += 1 } })
        await connection.close()
        await connection.close()
        // The callback runs synchronously inside `close()`, so the count is final here.
        #expect(closed.withLock { $0 } == 1)
    }

    @Test func aRequestCancelledBeforeItLeavesIsNeverSent() async throws {
        let rig = await makeConnection()
        let (connection, agent) = (rig.connection, rig.agent)
        let started = Gate()
        let release = Gate()
        let task = Task {
            await started.open()
            await release.wait()
            return try await connection.request("never-sent")
        }
        await started.wait()
        task.cancel()
        await release.open()
        await #expect(throws: CancellationError.self) { try await task.value }
        // A request that did go out and was answered afterwards proves the agent had time to receive the first one.
        let answer = try await connection.request("echo", ["n": 5])
        #expect(answer["n"]?.intValue == 5)
        await eventually("the second request at the agent") { await agent.requests("echo").count == 1 }
        #expect(await agent.requests("never-sent").isEmpty)
        await connection.close()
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
