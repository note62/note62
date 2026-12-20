import Foundation
import Testing

@testable import MCPKit

#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

@Suite(.timeLimit(.minutes(1))) struct LocalServerSharedTokenTests {
    /// #909: the server runs for the agents of the app without a shared token (external access off): no token but a
    /// scoped one is let in, and the shared one works only after it is set.
    @Test func withoutASharedTokenOnlyTheScopedTokensAreLetIn() async throws {
        let env = try await Env()
        let server = LocalMCPServer(token: nil, port: 0)
        let port = try server.start()
        defer { server.stop() }
        server.setVault(env.configuration)
        let scoped = MCPToken.generate()
        server.setScopedVault(token: scoped, env.configuration)
        // There is no shared description to hand out, but an agent gets the address with its own token.
        #expect(server.description == nil)
        #expect(server.description(scopedToken: scoped)?.url.absoluteString == "http://127.0.0.1:\(port)/mcp")
        let ping: JSONValue = ["jsonrpc": "2.0", "id": 1, "method": "ping", "params": ["_meta": Env.modernMeta]]
        func send(_ token: String) async throws -> Int {
            var request = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/mcp")!)
            request.httpMethod = "POST"
            request.httpBody = ping.serialized()
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            let (_, response) = try await URLSession.shared.data(for: request)
            return (response as? HTTPURLResponse)?.statusCode ?? 0
        }
        let shared = MCPToken.generate()
        #expect(try await send(shared) == 401)
        #expect(try await send(scoped) == 200)
        server.setToken(shared)
        #expect(try await send(shared) == 200)
        #expect(server.description?.token == shared)
        // Taking the shared token away again leaves the scoped one working.
        server.setToken(nil)
        #expect(try await send(shared) == 401)
        #expect(try await send(scoped) == 200)
        #expect(server.description == nil)
    }
}
