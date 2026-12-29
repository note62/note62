import Foundation
import MCPKit

// Programs outside the app with a token of their own, e.g. the extension for Raycast (docs/08, docs/10). A client opens
// what the shared token of the external agents opens and follows the same switch; it can be removed alone, and its name
// is in the audit log and in the version history. The names are in the settings, the tokens only in the Keychain.

/// A named client of the MCP server. Its token is not a part of it.
public struct McpClient: Identifiable, Codable, Equatable, Sendable {
    public let id: UUID
    public let name: String
    /// The permission "Journals: Names and New Entries" (docs/08); off unless the user allows it.
    public internal(set) var mayAddToJournals: Bool

    init(id: UUID, name: String, mayAddToJournals: Bool) {
        self.id = id
        self.name = name
        self.mayAddToJournals = mayAddToJournals
    }

    /// A client stored before there was the permission does not have it.
    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(UUID.self, forKey: .id)
        name = try values.decode(String.self, forKey: .name)
        mayAddToJournals = try values.decodeIfPresent(Bool.self, forKey: .mayAddToJournals) ?? false
    }
}

public enum McpClientError: Error, Equatable, Sendable {
    case emptyName
    /// Another client has the name, or the log uses it for the agents.
    case nameTaken
    case tokenStore(String)
}

/// Where the token of each client lives.
public protocol McpClientTokenStores: Sendable {
    func store(for client: UUID) -> any MCPTokenStore
}

public struct KeychainMcpClientTokenStores: McpClientTokenStores {
    public init() {}
    public func store(for client: UUID) -> any MCPTokenStore {
        KeychainMCPTokenStore(account: "client-" + client.uuidString.lowercased())
    }
}

/// In memory, for tests and debug runs.
public final class InMemoryMcpClientTokenStores: McpClientTokenStores, @unchecked Sendable {
    private let lock = NSLock()
    private var stores: [UUID: InMemoryMCPTokenStore] = [:]

    public init() {}

    public func store(for client: UUID) -> any MCPTokenStore {
        lock.withLock {
            let store = stores[client] ?? InMemoryMCPTokenStore()
            stores[client] = store
            return store
        }
    }
}

extension McpServerModel {
    static let clientsKey = "mcpServerClients"
    static let maximumClientName = 60

    static func storedClients(_ defaults: UserDefaults) -> [McpClient] {
        defaults.data(forKey: clientsKey).flatMap { try? JSONDecoder().decode([McpClient].self, from: $0) } ?? []
    }

    /// The name as it is stored: one line without control characters.
    static func clientName(_ typed: String) -> String {
        let flat = String(
            String.UnicodeScalarView(
                typed.unicodeScalars.map { CharacterSet.controlCharacters.contains($0) ? " " : $0 }))
        return String(flat.trimmingCharacters(in: .whitespacesAndNewlines).prefix(maximumClientName))
    }

    /// Adds a client with a new token.
    @discardableResult
    public func addClient(
        named typed: String, mayAddToJournals: Bool = false
    ) throws(McpClientError) -> McpClient {
        let name = Self.clientName(typed)
        guard !name.isEmpty else { throw .emptyName }
        let taken = clients.map(\.name) + LocalMCPServer.reservedNames
        guard !taken.contains(where: { $0.caseInsensitiveCompare(name) == .orderedSame }) else { throw .nameTaken }
        let client = McpClient(id: UUID(), name: name, mayAddToJournals: mayAddToJournals)
        try storeNewToken(of: client)
        clients.append(client)
        clientsDidChange()
        return client
    }

    /// Gives the client a new token; the old one is refused from now on. The other clients are not touched.
    public func regenerateToken(of client: McpClient) throws(McpClientError) {
        guard clients.contains(where: { $0.id == client.id }) else { return }
        try storeNewToken(of: client)
        clientsDidChange()
    }

    /// Gives a client the permission for journals or takes it back. It counts at once, the token stays.
    public func setMayAddToJournals(_ allowed: Bool, for client: McpClient) {
        guard let index = clients.firstIndex(where: { $0.id == client.id }),
            clients[index].mayAddToJournals != allowed
        else { return }
        clients[index].mayAddToJournals = allowed
        clientsDidChange()
    }

    /// Removes one client: its token is refused at once, also when the Keychain does not delete it (nothing reads it
    /// any more).
    public func removeClient(_ client: McpClient) {
        clients.removeAll { $0.id == client.id }
        clientTokens[client.id] = nil
        clientsDidChange()
        try? clientStores.store(for: client.id).removeToken()
    }

    /// The token of a client; `nil` when it cannot be read from the Keychain (a new one helps).
    public func token(of client: McpClient) -> String? { clientTokens[client.id] }

    private func storeNewToken(of client: McpClient) throws(McpClientError) {
        let fresh = MCPToken.generate()
        do {
            try clientStores.store(for: client.id).setToken(fresh)
        } catch {
            throw .tokenStore(Self.message(error))
        }
        clientTokens[client.id] = fresh
    }

    private func clientsDidChange() {
        defaults.set(try? JSONEncoder().encode(clients), forKey: Self.clientsKey)
        applyClients()
    }

    /// Reads the tokens that are not known yet (the server starts for the programs outside the app).
    func loadClientTokens() {
        for client in clients where clientTokens[client.id] == nil {
            guard let token = try? clientStores.store(for: client.id).token(), !token.isEmpty else { continue }
            clientTokens[client.id] = token
        }
    }

    /// Lets the clients in while the server is open to the programs outside the app, and nobody otherwise.
    func applyClients() {
        guard servesExternalPrograms else { return externalServer?.setClients([]) ?? () }
        externalServer?.setClients(
            clients.compactMap { client in
                clientTokens[client.id].map {
                    MCPNamedClient(name: client.name, token: $0, mayAddToJournals: client.mayAddToJournals)
                }
            })
    }
}
