import Foundation

/// What the settings of a remote agent say about the protection of the connection (ADR 0014): it is encrypted with the
/// vault key only when the agent runs on the server of the encrypted synchronization; otherwise TLS protects it alone.
public enum RemoteAgentTransportNotice {
    /// For an agent whose connection has TLS only.
    public static var general: String {
        String(
            localized: """
                The connection to a remote agent is protected by TLS only, unless it runs on the server of the \
                encrypted synchronization of the vault. Whoever ends TLS on the way (a reverse proxy, the inspection \
                of a network) can otherwise read the notes the agent works with.
                """)
    }

    /// For an agent on the server of the encrypted synchronization.
    public static var encrypted: String {
        String(
            localized: """
                This agent runs on the server of your encrypted synchronization: the connection is encrypted with the \
                key of the vault.
                """)
    }

    /// Whether the agent at `address` runs on the server that the encrypted synchronization `account` talks to
    /// (the same host name; the port and the path differ between the services of one server).
    public static func sharesEncryptedSyncServer(address: String, account: SyncAccount) -> Bool {
        guard account.kind == .webDAV, account.isEncrypted, let syncHost = host(of: account.webDAVURL),
            let agentHost = host(of: address)
        else { return false }
        return syncHost == agentHost
    }

    private static func host(of address: String) -> String? {
        guard let host = URL(string: address.trimmingCharacters(in: .whitespaces))?.host(percentEncoded: false),
            !host.isEmpty
        else { return nil }
        return host.lowercased()
    }
}
