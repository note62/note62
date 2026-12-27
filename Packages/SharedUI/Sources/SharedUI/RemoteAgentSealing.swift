import AgentKit
import Foundation
import SyncKit

/// What the connection to the remote agent at an address of a vault must be (ADR 0014).
public typealias RemoteAgentSecurityProvider =
    @Sendable (_ vault: UUID?, _ endpoint: ACPRemoteEndpoint) async -> AgentChannelSecurity

/// The connection to a remote agent that runs on the server of the encrypted synchronization is sealed with the vault
/// key; every other one is protected by TLS only.
public enum RemoteAgentSecurity {
    public static let plain: RemoteAgentSecurityProvider = { _, _ in .plain }

    /// Decided by the synchronization account of the vault and the key of this device. The server is told apart by its
    /// host name (``RemoteAgentTransportNotice/sharesEncryptedSyncServer(address:account:)``). A missing key is not a
    /// reason to go without encryption: there is no connection then.
    public static func provider(
        accounts: any SyncAccountStore, keys: any VaultKeyStore
    ) -> RemoteAgentSecurityProvider {
        { vault, endpoint in
            guard let vault, let account = accounts.load(vault: vault),
                RemoteAgentTransportNotice.sharesEncryptedSyncServer(
                    address: endpoint.url.absoluteString, account: account)
            else { return .plain }
            let key = try? await keys.loadKey(account: AdapterPreparation.keyAccount(vault))
            // The server says which vault it is; a key of another vault opens nothing.
            return .encrypted(key: key, vaultID: nil)
        }
    }

    #if canImport(Security)
    /// The app: its accounts and the Keychain.
    public static var live: RemoteAgentSecurityProvider {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return provider(accounts: FileSyncAccountStore(applicationSupport: support), keys: KeychainVaultKeyStore())
    }
    #endif
}

/// Opens the sockets of a remote agent so that the dialer of AgentKit sees plain messages either way: for a connection
/// that must be encrypted, what goes over the wire is sealed here.
struct SealedRemoteSocketConnector: ACPRemoteSocketConnector {
    /// The request header of a client that can seal the messages (note62d).
    static let header = "X-Note62-ACP-Encryption"

    let base: any ACPRemoteSocketConnector
    let security: @Sendable () async -> AgentChannelSecurity

    func connect(_ request: ACPRemoteRequest, maxMessageBytes: Int) async throws -> any ACPRemoteSocket {
        let security = await security()
        guard case .encrypted(let key, _) = security else {
            return try await base.connect(request, maxMessageBytes: maxMessageBytes)
        }
        guard key != nil else { throw ACPRemoteLinkError.failed(.encryptionKeyMissing) }
        var request = request
        request.headers[Self.header] = "1"
        let socket = try await base.connect(request, maxMessageBytes: maxMessageBytes + AgentChannel.overhead)
        return SealedRemoteSocket(base: socket, security: security)
    }
}

/// One encrypted connection. The first ``receive()`` answers the offer of the server, so the time limit of the hello
/// covers the handshake. Whatever is not the offer or the next sealed message closes it: it never goes on in the clear.
final class SealedRemoteSocket: ACPRemoteSocket, @unchecked Sendable {
    private let base: any ACPRemoteSocket
    private let security: AgentChannelSecurity
    private let lock = NSLock()
    private var channel: AgentChannel?
    /// The last message being sent: they leave in the order they were sealed.
    private var sending: Task<Void, any Error>?

    init(base: any ACPRemoteSocket, security: AgentChannelSecurity) {
        self.base = base
        self.security = security
    }

    func receive() async throws -> ACPRemoteFrame {
        guard let channel = lock.withLock({ channel }) else {
            try await handshake()
            return try await receive()
        }
        guard case .binary(let frame) = try await base.receive(), let content = try? channel.receiver.open(frame),
            let text = String(bytes: content, encoding: .utf8)
        else { throw refuse(.protocolViolation) }
        return .text(text)
    }

    private func handshake() async throws {
        guard case .text(let text) = try await base.receive() else { throw refuse(.protocolViolation) }
        // A hello in the clear: a server without the encryption, or one that does not encrypt this vault.
        if JSONValue.parse(Data(text.utf8))?["event"]?.stringValue == "hello" { throw refuse(.unsupportedProtocol) }
        guard let offer = try? JSONDecoder().decode(AgentChannelGreeting.self, from: Data(text.utf8)),
            let result = try? AgentChannelHandshake.answer(offer, security), let answer = result.answer,
            let greeting = String(bytes: try JSONEncoder().encode(answer), encoding: .utf8)
        else { throw refuse(.protocolViolation) }
        try await base.send(greeting)
        lock.withLock { channel = result.channel }
    }

    private func refuse(_ failure: ACPRemoteFailure) -> ACPRemoteLinkError {
        base.close(code: Int(AgentChannel.failureCloseCode))
        return .failed(failure)
    }

    func send(_ text: String) async throws {
        let task = try lock.withLock { () -> Task<Void, any Error> in
            guard let channel else { throw ACPRemoteSocketError.failed }
            let previous = sending
            let base = base
            let task = Task {
                _ = await previous?.result
                try await base.send(try channel.sender.seal(Data(text.utf8)))
            }
            sending = task
            return task
        }
        try await task.value
    }

    func ping() async throws { try await base.ping() }

    func close(code: Int) { base.close(code: code) }
}
