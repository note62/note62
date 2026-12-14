import Foundation
import Testing

@testable import AgentKit

private func isDisconnected(_ state: ACPRemoteState) -> Bool {
    if case .disconnected = state { true } else { false }
}

private func options(maxBytes: Int = 1_024, maxIgnored: Int = 3) -> ACPRemoteOptions {
    var options = LinkRig.defaultOptions
    options.maxMessageBytes = maxBytes
    options.maxIgnoredFrames = maxIgnored
    return options
}

private struct IgnoringHandler: ACPMessageHandler {
    func handleRequest(method: String, params: JSONValue?) async throws -> JSONValue {
        throw ACPError.rpc(code: ACPErrorCode.methodNotFound, message: "Method not found: \(method)")
    }
    func handleNotification(method: String, params: JSONValue?) async {}
}

/// What comes from the network is untrusted: none of this may bring the client down, and what ends the connection
/// says why.
@Suite("ACP remote link: input from the network")
struct ACPRemoteInputTests {
    private func connected(_ rig: LinkRig) async throws -> (FakeSocket, ACPRemoteTransport) {
        let socket = FakeSocket()
        socket.hello()
        rig.connector.enqueue(socket)
        let transport = try await rig.link.open()
        return (socket, transport)
    }

    @Test func aMessageOverTheLimitEndsTheConnection() async throws {
        let rig = try LinkRig.make(options: options())
        let (socket, transport) = try await connected(rig)
        socket.push(String(repeating: "x", count: 2_000))

        let down = await rig.states.wait(isDisconnected)
        #expect(down == .disconnected(.protocolViolation))
        #expect(socket.closedWith == [ACPRemoteCloseCode.messageTooBig])
        let ended = await Result { for try await _ in transport.messages {} }
        #expect(throws: ACPError.lineTooLong(1_024)) { try ended.get() }
        await rig.link.close()
    }

    @Test func aMessageJustUnderTheLimitPasses() async throws {
        let rig = try LinkRig.make(options: options(maxBytes: 64))
        let (socket, transport) = try await connected(rig)
        let text = String(repeating: "x", count: 64)
        socket.push(text)
        var iterator = transport.messages.makeAsyncIterator()
        let message = try await iterator.next()
        #expect(message.map(utf8) == text)
        await rig.link.close()
    }

    @Test func aMessageTheClientWouldSendOverTheLimitIsNotSent() async throws {
        let rig = try LinkRig.make(options: options(maxBytes: 64))
        let (socket, transport) = try await connected(rig)
        await #expect(throws: ACPError.lineTooLong(64)) { try await transport.send(Data(count: 100)) }
        // Only the configuration of the policy was sent.
        #expect(socket.sent.count == 1)
        await rig.link.close()
    }

    @Test func aFloodOfFramesNobodyCanUseEndsTheConnection() async throws {
        let rig = try LinkRig.make(options: options(maxIgnored: 3))
        let (socket, _) = try await connected(rig)
        for _ in 0..<4 { socket.pushBinary() }
        let down = await rig.states.wait(isDisconnected)
        #expect(down == .disconnected(.protocolViolation))
        #expect(socket.closedWith == [ACPRemoteCloseCode.policyViolation])
        await rig.link.close()
    }

    @Test func framesWithoutAMessageAreCountedInARowNotInTotal() async throws {
        let rig = try LinkRig.make(options: options(maxIgnored: 3))
        let (socket, transport) = try await connected(rig)
        for _ in 0..<5 {
            for _ in 0..<3 { socket.pushBinary() }
            socket.push("{}")
        }
        var received = 0
        for try await _ in transport.messages {
            received += 1
            if received == 5 { break }
        }
        #expect(received == 5)
        #expect(socket.closedWith.isEmpty)
        await rig.link.close()
    }

    @Test func aFloodIsReportedAsWhatItIsNotAsALongLine() async throws {
        let rig = try LinkRig.make(options: options(maxIgnored: 3))
        let (socket, transport) = try await connected(rig)
        for _ in 0..<4 { socket.pushBinary() }
        let ended = await Result { for try await _ in transport.messages {} }
        #expect(throws: ACPError.malformed("The server sent too many frames that carry no message.")) {
            try ended.get()
        }
        await rig.link.close()
    }

    @Test func messagesNobodyReadsDoNotFillTheMemory() async throws {
        let rig = try LinkRig.make(options: options(maxBytes: 4_096))
        let (socket, transport) = try await connected(rig)
        for _ in 0...ACPRemoteTransport.maxQueuedMessages { socket.push("{}") }
        let down = await rig.states.wait(isDisconnected)
        #expect(down == .disconnected(.protocolViolation))
        #expect(socket.closedWith == [ACPRemoteCloseCode.policyViolation])
        _ = transport
        await rig.link.close()
    }

    @Test func aFewBinaryAndEmptyFramesAreSkipped() async throws {
        let rig = try LinkRig.make(options: options(maxIgnored: 3))
        let (socket, transport) = try await connected(rig)
        socket.pushBinary()
        socket.push("")
        socket.push("{\"jsonrpc\":\"2.0\"}")
        var iterator = transport.messages.makeAsyncIterator()
        let message = try await iterator.next()
        #expect(message.map(utf8) == "{\"jsonrpc\":\"2.0\"}")
        await rig.link.close()
    }

    @Test func invalidJsonAndUnexpectedMessagesAreAnsweredAndTheConnectionStaysUp() async throws {
        let rig = try LinkRig.make(options: options(maxBytes: 4_096))
        let (socket, transport) = try await connected(rig)
        let connection = ACPConnection(transport: transport)
        await connection.start(handler: IgnoringHandler())
        socket.handleClientMessages { text in
            guard let value = JSONValue.parse(Data(text.utf8)), value["method"]?.stringValue == "ping",
                let id = value["id"]
            else { return }
            socket.push(JSONValue.object(["jsonrpc": "2.0", "id": id, "result": "pong"]).text)
        }

        socket.push("this is not json")
        socket.push("[1,2,3]")
        socket.push("{\"jsonrpc\":\"1.0\",\"method\":\"x\",\"id\":1}")
        socket.push("{\"jsonrpc\":\"2.0\",\"id\":999,\"result\":{}}")
        socket.push("{\"jsonrpc\":\"2.0\",\"method\":\"who/knows\",\"params\":{\"a\":[1,{\"b\":null}]}}")
        socket.push("{\"jsonrpc\":\"2.0\",\"id\":7,\"method\":\"unknown/request\"}")
        let reply = try await connection.request("ping")
        #expect(reply == "pong")

        // Everything before the pong was handled, in order, so the answers are out already.
        let answers = socket.sent
        #expect(answers.contains { $0.contains("-32700") })
        #expect(answers.contains { $0.contains("-32600") })
        let state = await rig.link.state
        #expect(state == .connected)
        await connection.close()
        await rig.link.close()
    }

    @Test func aSocketThatDiedMakesSendFailWithoutCrashing() async throws {
        let rig = try LinkRig.make()
        let (socket, transport) = try await connected(rig)
        socket.serverDrop()
        await rig.states.wait(isDisconnected)
        await #expect(throws: ACPError.self) { try await transport.send(Data("{}".utf8)) }
        await rig.link.close()
    }

    @Test func aConflictEventIsNotAMessageOfTheAgentAndComesOutOfTheConflictStream() async throws {
        let rig = try LinkRig.make()
        let (socket, transport) = try await connected(rig)
        socket.push(#"{"copy":"Plán (konflikt fake 2026-12-14 1000).md","event":"conflict","path":"Plán.md"}"#)
        socket.push(#"{"deleted":true,"event":"conflict","path":"Smazaná.md"}"#)
        socket.push(#"{"jsonrpc":"2.0","method":"after"}"#)
        var conflicts = transport.conflicts.makeAsyncIterator()
        let first = await conflicts.next()
        let second = await conflicts.next()
        #expect(first == ACPRemoteConflict(path: "Plán.md", copy: "Plán (konflikt fake 2026-12-14 1000).md"))
        #expect(second == ACPRemoteConflict(path: "Smazaná.md", copy: nil, deleted: true))
        // The agent connection sees only the message of the agent.
        var messages = transport.messages.makeAsyncIterator()
        let message = try await messages.next()
        #expect(message.map(utf8)?.contains("\"after\"") == true)
        await rig.link.close()
    }

    @Test func eventsThatAreNotConflictsAreSkippedAndAFloodOfThemEndsTheConnection() async throws {
        let rig = try LinkRig.make(options: options(maxIgnored: 3))
        let (socket, _) = try await connected(rig)
        // An unknown event and a conflict without a path say nothing; they are not passed on as messages.
        for _ in 0..<2 { socket.push(#"{"event":"later"}"#) }
        socket.push(#"{"event":"conflict"}"#)
        socket.push(#"{"event":"later"}"#)
        let down = await rig.states.wait(isDisconnected)
        #expect(down == .disconnected(.protocolViolation))
        await rig.link.close()
    }

    @Test func aMessageOfTheAgentThatMentionsAnEventIsStillAMessage() async throws {
        let rig = try LinkRig.make()
        let (socket, transport) = try await connected(rig)
        let text = #"{"jsonrpc":"2.0","method":"session/update","params":{"text":"\"event\":\"conflict\""}}"#
        socket.push(text)
        var messages = transport.messages.makeAsyncIterator()
        let message = try await messages.next()
        #expect(message.map(utf8) == text)
        await rig.link.close()
    }
}
