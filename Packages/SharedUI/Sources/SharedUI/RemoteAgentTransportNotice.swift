import Foundation

/// What the settings of a remote agent say about the protection of the connection (`docs/adr/0008-sifrovany-prenos-note62d.md`,
/// point 6): the link is protected by TLS only. The encryption of the vault (ADR 0007) and the encrypted transport of
/// `note62d` cover the synchronization, not this connection, so whoever ends TLS on the way (a reverse proxy of
/// someone else, the inspection of a network) sees what the agent reads and writes.
public enum RemoteAgentTransportNotice {
    /// Shown for every remote agent.
    public static var general: String {
        String(
            localized: """
                The connection to a remote agent is protected by TLS only. The encryption of the vault and the \
                encrypted transport of the synchronization do not apply to it: whoever ends TLS on the way (a reverse \
                proxy, the inspection of a network) can read the notes the agent works with.
                """)
    }

    /// Shown in addition when the synchronization account of the same server is encrypted: the user may take the
    /// whole connection for encrypted.
    public static var encryptedAccount: String {
        String(
            localized: """
                The synchronization with this server is encrypted, but this connection is not: the agent receives \
                and sends the notes readable, protected by TLS only.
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
