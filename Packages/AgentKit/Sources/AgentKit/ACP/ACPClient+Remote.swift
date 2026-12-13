import Foundation

extension ACPPromptBlock {
    /// A note of a remote agent: named by its vault-relative path. No local path and no content leave the device;
    /// the agent reads its own copy of the vault on the server.
    static func vaultNote(_ path: String) -> ACPPromptBlock { .text("Note in the vault: \(path)") }
}

extension ACPClient {
    /// The `cwd` and `mcpServers` of every request that starts or takes up a session (`session/new`, `session/load`).
    /// This is the one place that decides what leaves the device: a remote agent gets `/` (the server uses the root
    /// of its own copy of the vault) and no MCP servers, because a local server and its authorization never go out.
    func sessionParameters(
        mcpServers: [ACPMCPServer], capabilities: ACPAgentCapabilities
    ) throws -> [String: JSONValue] {
        let servers = configuration.isRemote ? [] : mcpServers
        try ACPMCPServer.validate(servers, against: capabilities)
        return ["cwd": .string(configuration.isRemote ? "/" : rootPath), "mcpServers": .array(servers.map(\.json))]
    }
}
