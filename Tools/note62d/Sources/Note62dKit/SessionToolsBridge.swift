import Foundation
import MCPKit

#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// `note62d mcp-bridge`: the command an agent of this server starts for its Note62 tools. Lines of JSON come in on
/// stdin, go to the MCP endpoint over HTTP and come back on stdout; the address and the token of the session are in
/// the environment (not in the arguments, which every process can read).
public enum SessionToolsBridge {
    /// - Returns: false when the environment does not say where the tools are.
    public static func run(environment: [String: String] = ProcessInfo.processInfo.environment) async -> Bool {
        guard let address = environment[ACPToolServer.addressVariable], let url = URL(string: address),
            let token = environment[ACPToolServer.tokenVariable], !token.isEmpty, url.scheme == "http"
        else { return false }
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
        // A discarding group releases a finished request at once: a session lasts as long as the conversation.
        await withDiscardingTaskGroup { group in
            while let line = readLine(strippingNewline: true) {
                guard !line.trimmingCharacters(in: .whitespaces).isEmpty else { continue }
                group.addTask {
                    guard let reply = await bridge.handle(line: line) else { return }
                    output.withLock { FileHandle.standardOutput.write(Data((reply + "\n").utf8)) }
                }
            }
        }
        return true
    }
}
