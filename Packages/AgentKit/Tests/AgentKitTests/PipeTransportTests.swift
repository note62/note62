import Foundation
import Testing

@testable import AgentKit

@Suite("Pipe transport")
struct PipeTransportTests {
    private func next(_ iterator: inout AsyncThrowingStream<Data, any Error>.Iterator) async throws -> String? {
        try await iterator.next().map { utf8($0) }
    }

    @Test func messagesTravelAsLines() async throws {
        let (client, agent) = makePipePair()
        var incoming = agent.messages.makeAsyncIterator()
        try await client.send(Data("{\"a\":1}".utf8))
        try await client.send(Data("{\"b\":2}".utf8))
        #expect(try await next(&incoming) == "{\"a\":1}")
        #expect(try await next(&incoming) == "{\"b\":2}")
        await client.close()
        await agent.close()
    }

    @Test func closingOneSideEndsTheStreamOfTheOther() async throws {
        let (client, agent) = makePipePair()
        var incoming = client.messages.makeAsyncIterator()
        try await agent.send(Data("last".utf8))
        await agent.close()
        #expect(try await next(&incoming) == "last")
        #expect(try await next(&incoming) == nil)
        await client.close()
    }

    @Test func aMessageWithALineBreakIsRefused() async throws {
        let (client, agent) = makePipePair()
        await #expect(throws: ACPError.self) { try await client.send(Data("a\nb".utf8)) }
        await client.close()
        await agent.close()
    }

    @Test func sendingAfterCloseThrows() async throws {
        let (client, agent) = makePipePair()
        await client.close()
        await #expect(throws: ACPError.self) { try await client.send(Data("x".utf8)) }
        await agent.close()
    }

    @Test func sendingToAGonePeerThrowsInsteadOfCrashing() async throws {
        // The reading end of the output pipe is closed: a write raises SIGPIPE, which the transport turns into an
        // error.
        let toPeer = Pipe()
        let fromPeer = Pipe()
        try toPeer.fileHandleForReading.close()
        let transport = PipeTransport(input: fromPeer.fileHandleForReading, output: toPeer.fileHandleForWriting)
        await #expect(throws: ACPError.self) { try await transport.send(Data("x".utf8)) }
        await transport.close()
        try fromPeer.fileHandleForWriting.close()
    }
}
