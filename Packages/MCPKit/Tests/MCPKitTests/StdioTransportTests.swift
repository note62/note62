import Foundation
import Testing

@testable import MCPKit

/// The transport over two pipes: one for what the client writes, one for what the server answers.
@Suite(.timeLimit(.minutes(1)))
struct StdioTransportTests {
    /// Reads `count` lines from the server output (blocking, off the cooperative pool).
    private func readLines(_ handle: FileHandle, count: Int) async -> [String] {
        await Task.detached {
            var data = Data()
            var lines: [String] = []
            while lines.count < count {
                let chunk = handle.availableData  // returns what is there; empty only at the end of the stream
                if chunk.isEmpty { break }
                data.append(chunk)
                while let newline = data.firstIndex(of: 0x0A) {
                    lines.append(String(bytes: data[data.startIndex..<newline], encoding: .utf8) ?? "")
                    data = Data(data[data.index(after: newline)...])
                }
            }
            return lines
        }.value
    }

    private func send(_ handle: FileHandle, _ text: String) throws {
        try handle.write(contentsOf: Data((text + "\n").utf8))
    }

    @Test func fullSessionOverPipes() async throws {
        let toServer = Pipe()
        let fromServer = Pipe()
        let env = try await Env()
        let transport = StdioTransport(input: toServer.fileHandleForReading, output: fromServer.fileHandleForWriting)
        let running = Task { await transport.run(server: env.server) }

        try send(
            toServer.fileHandleForWriting,
            #"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-11-25","#
                + #""capabilities":{},"clientInfo":{"name":"t","version":"1"}}}"#
        )
        try send(toServer.fileHandleForWriting, #"{"jsonrpc":"2.0","method":"notifications/initialized"}"#)
        try send(toServer.fileHandleForWriting, #"{"jsonrpc":"2.0","id":2,"method":"tools/list"}"#)
        // Unicode in a string argument and in the result.
        try send(
            toServer.fileHandleForWriting,
            #"{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"search_notes","#
                + #""arguments":{"query":"žluťoučký kůň"}}}"#
        )
        try send(toServer.fileHandleForWriting, #"{"jsonrpc":"2.0","id":4,"method":"ping"}"#)

        let lines = await readLines(fromServer.fileHandleForReading, count: 4)
        try toServer.fileHandleForWriting.close()
        await running.value

        #expect(lines.count == 4)
        let responses = Dictionary(
            uniqueKeysWithValues: lines.compactMap { text -> (Int, JSONValue)? in
                guard let value = JSONValue.parse(Data(text.utf8)), let id = value["id"]?.intValue else { return nil }
                return (id, value)
            })
        #expect(responses[1]?["result"]?["protocolVersion"] == "2025-11-25")
        #expect(responses[2]?["result"]?["tools"]?.arrayValue?.count == 11)
        let hits = responses[3]?["result"]?["structuredContent"]?["items"]?.arrayValue ?? []
        #expect(hits.contains { $0["path"] == "Resources/Český název s diakritikou.md" })
        #expect(responses[3]?["result"]?["content"]?.arrayValue?.first?["text"]?.stringValue?.contains("Český") == true)
        #expect(responses[4]?["result"] == [:])
        // Each message is one line: the text of a result contains no raw line break.
        #expect(lines.allSatisfy { !$0.contains("\r") })
    }

    @Test func cancellationAndOversizeLinesOverPipes() async throws {
        let toServer = Pipe()
        let fromServer = Pipe()
        let server = stubServer { _ in
            try await Task.sleep(for: .seconds(60))
            return ToolOutput([:])
        }
        let transport = StdioTransport(
            input: toServer.fileHandleForReading, output: fromServer.fileHandleForWriting, maxLineBytes: 2000)
        let running = Task { await transport.run(server: server) }
        let meta =
            #""_meta":{"io.modelcontextprotocol/protocolVersion":"2026-07-28","#
            + #""io.modelcontextprotocol/clientCapabilities":{}}"#

        try send(
            toServer.fileHandleForWriting,
            #"{"jsonrpc":"2.0","id":"a","method":"tools/call","params":{"name":"stub","# + meta + "}}")
        try send(
            toServer.fileHandleForWriting,
            #"{"jsonrpc":"2.0","method":"notifications/cancelled","params":{"requestId":"a"}}"#)
        // A line over the limit is rejected, the next line is still understood.
        try send(toServer.fileHandleForWriting, String(repeating: "x", count: 5000))
        try send(toServer.fileHandleForWriting, #"{"jsonrpc":"2.0","id":2,"method":"ping"}"#)

        let lines = await readLines(fromServer.fileHandleForReading, count: 2)
        try toServer.fileHandleForWriting.close()
        await running.value

        #expect(lines.count == 2)
        let parsed = lines.compactMap { JSONValue.parse(Data($0.utf8)) }
        #expect(parsed.contains { $0["error"]?["code"] == -32600 && $0["id"] == .null })
        #expect(parsed.contains { $0["id"] == 2 && $0["result"] == [:] })
        // Nothing was written for the cancelled request "a".
        #expect(!parsed.contains { $0["id"] == "a" })
    }
}
