import Foundation
import Hummingbird
import MCPKit

// The Note62 tools of the server's own agent (docs/13, "Vzdálení ACP agenti"): while a session runs, the MCP
// endpoint of the vault takes a token made for that session only, and the agent is given a bridge to it.

/// The tools of one running session and the token that opens them.
struct ACPToolSession: Sendable {
    let vault: String
    /// Named as the token of the client, so the logs say whose agent it is; it may write when the client's may.
    let token: AccessToken
    let endpoint: MCPEndpoint

    init(vault: String, client: String, permission: Permission, endpoint: MCPEndpoint) {
        self.vault = vault
        self.endpoint = endpoint
        token = AccessToken(name: client, secret: SecretDigest.generate(), permission: permission, scopes: [.mcp])
    }
}

/// The tool sessions that run now.
final class ACPToolSessions: @unchecked Sendable {
    private let lock = NSLock()
    private var sessions: [String: ACPToolSession] = [:]

    func add(_ session: ACPToolSession) { lock.withLock { sessions[session.token.secret] = session } }
    func remove(_ session: ACPToolSession) { lock.withLock { sessions[session.token.secret] = nil } }

    /// The session of the bearer token of a request for `vault`, nil for any other token.
    func session(authorization: String?, vault: String) -> ACPToolSession? {
        let open = lock.withLock { Array(sessions.values) }.filter { $0.vault == vault }
        guard let token = TokenAuthenticator(tokens: open.map(\.token)).authenticate(authorization: authorization)
        else { return nil }
        return open.first { $0.token.secret == token.secret }
    }
}

extension VaultService {
    /// The tools for an agent, without what its working copy does not have: the excluded and the protected folders
    /// (locked notes and the metadata are never read). With `changes` also the write tools, which write like the ones
    /// of the other clients: with the version history and the audit log.
    /// - Throws: when the protected folders cannot be read.
    func agentTools(
        changes: ACPToolChanges?, log: @escaping @Sendable (String) -> Void
    ) throws -> MCPEndpoint {
        var configuration = toolConfiguration
        configuration.excludedFolders += try ProtectedFolders(vault: configuration.vault).folders
        var writeTools: @Sendable (AccessToken, String) -> [MCPTool] = { _, _ in [] }
        if let changes {
            var sessionWrites = writes
            sessionWrites.notes = configuration
            sessionWrites.changing = { try changes.willChange($0) }
            // The agent has its copy for files: no upload links.
            sessionWrites.uploadTool = nil
            let prepared = sessionWrites
            writeTools = { token, _ in
                let actor = WriteActor(name: token.name)
                return (noteWriteTools(prepared, actor: actor) + habitWriteTools(prepared, actor: actor))
                    .map(changes.wrap)
            }
        }
        return MCPEndpoint(
            tools: readOnlyNoteTools(configuration) + habitTools(configuration), writeTools: writeTools,
            info: MCPServerInfo(name: "note62d", title: "Note62", version: NoteServer.version),
            instructions: Self.serverInstructions, log: log)
    }
}

/// How the agent reaches the tools: the entry of `mcpServers` of a session, a command (every ACP agent can start
/// one) that passes the messages to the server.
enum ACPToolServer {
    static let addressVariable = "NOTE62_MCP_URL"
    static let tokenVariable = "NOTE62_MCP_TOKEN"

    /// The address of this server as a program on its machine reaches it.
    static func address(host: String, port: Int, vault: String) -> String {
        let name =
            switch host {
            case "0.0.0.0", "": "127.0.0.1"
            case "::": "[::1]"
            default: host.contains(":") ? "[\(host)]" : host
            }
        let path = vault.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? vault
        return "http://\(name):\(port)/v/\(path)/mcp"
    }

    static func entry(command: String, address: String, token: String) -> JSONValue {
        func variable(_ name: String, _ value: String) -> JSONValue {
            .object(["name": .string(name), "value": .string(value)])
        }
        return .object([
            "name": "note62", "command": .string(command), "args": .array(["mcp-bridge"]),
            "env": .array([variable(addressVariable, address), variable(tokenVariable, token)]),
        ])
    }
}
