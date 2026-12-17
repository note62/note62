import Foundation
import MCPKit

// note62-mcp-bridge: lets an agent that starts MCP servers as commands use the MCP server of the Note62 app.
// The app lists it in `session/new` as a stdio server and puts the address and the token of the agent session in
// the environment (not in the arguments, which every process can read). Lines of JSON come in on stdin, go to the
// server over HTTP and come back on stdout; diagnostics go to stderr. It reads no note itself (docs/08).

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data(("note62-mcp-bridge: " + message + "\n").utf8))
    exit(2)
}

let environment = ProcessInfo.processInfo.environment
guard let address = environment["NOTE62_MCP_URL"], let url = URL(string: address),
    let token = environment["NOTE62_MCP_TOKEN"], !token.isEmpty
else { fail("NOTE62_MCP_URL and NOTE62_MCP_TOKEN are needed. The Note62 app sets them for its agents.") }
guard url.scheme == "http", ["127.0.0.1", "localhost"].contains(url.host ?? "") else {
    fail("The server has to be on this Mac (http://127.0.0.1:<port>/mcp).")
}

signal(SIGPIPE, SIG_IGN)

let session = URLSession(configuration: .ephemeral)

let bridge = StdioHTTPBridge { request in
    var urlRequest = URLRequest(url: url, timeoutInterval: 600)
    urlRequest.httpMethod = "POST"
    urlRequest.httpBody = request.body
    urlRequest.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
    urlRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
    for (name, value) in request.headers { urlRequest.setValue(value, forHTTPHeaderField: name) }
    let (body, response) = try await session.data(for: urlRequest)
    guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
    var headers: [String: String] = [:]
    for (name, value) in http.allHeaderFields {
        if let name = name as? String, let value = value as? String { headers[name.lowercased()] = value }
    }
    return BridgeResponse(status: http.statusCode, headers: headers, body: body)
}

let output = NSLock()
func write(_ line: String) {
    output.withLock {
        FileHandle.standardOutput.write(Data((line + "\n").utf8))
    }
}

// A discarding group releases a finished request at once: a session lasts as long as the conversation.
await withDiscardingTaskGroup { group in
    while let line = readLine(strippingNewline: true) {
        guard !line.trimmingCharacters(in: .whitespaces).isEmpty else { continue }
        group.addTask {
            if let reply = await bridge.handle(line: line) { write(reply) }
        }
    }
}
