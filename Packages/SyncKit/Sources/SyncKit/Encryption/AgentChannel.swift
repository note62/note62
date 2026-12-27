import Foundation
import LockKit

#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif

// The encryption of the connection of a remote agent with the vault key of encrypted transfer
// (`docs/adr/0014-sifrovani-spojeni-agenta.md`). The core only: what goes over the WebSocket is up to its ends.

/// The only error of the channel. It says nothing of the reason on purpose: an end that gets it closes the
/// connection with ``AgentChannel/failureCloseCode`` and no text.
public enum AgentChannelError: Error, Equatable, Sendable {
    case broken
}

/// What an end asks of a connection. It comes from its own settings, never from the other end.
public enum AgentChannelSecurity: Sendable {
    /// The vault does not use encrypted transfer: TLS only, as before.
    case plain
    /// The vault uses encrypted transfer. Without the key (a locked server, a lost Keychain item) there is no
    /// connection at all.
    /// `vaultID` is nil for a client that does not keep it: the offer of the server names the vault.
    case encrypted(key: VaultKey?, vaultID: String?)
}

/// What each end says in the clear before the first sealed message: the version and its new random salt.
public struct AgentChannelGreeting: Codable, Equatable, Sendable {
    public var version: Int
    public var salt: Data
    /// In the offer of the server only.
    public var vaultID: String?

    public init(version: Int, salt: Data, vaultID: String? = nil) {
        self.version = version
        self.salt = salt
        self.vaultID = vaultID
    }
}

/// The handshake: the server offers, the client answers, both derive the keys. An end that asks for encryption never
/// continues without it, and an end that does not never continues with an end that does.
public enum AgentChannelHandshake {
    public static let version = 1
    static let saltLength = 32

    /// The server's offer for one new connection, nil for a plain connection.
    public static func offer(
        _ security: AgentChannelSecurity, random: any LockRandom = SystemLockRandom()
    ) throws -> AgentChannelOffer? {
        guard case .encrypted(let key, let vaultID) = security else { return nil }
        guard let key, let vaultID else { throw AgentChannelError.broken }
        var offered = try greeting(random)
        offered.vaultID = vaultID
        return AgentChannelOffer(greeting: offered, key: key, vaultID: vaultID)
    }

    /// What the client does with the greeting of the server (nil: the server offered none).
    /// - Returns: the client's greeting and its end of the channel, both nil for a plain connection.
    public static func answer(
        _ offer: AgentChannelGreeting?, _ security: AgentChannelSecurity, random: any LockRandom = SystemLockRandom()
    ) throws -> (answer: AgentChannelGreeting?, channel: AgentChannel?) {
        switch security {
        case .plain:
            guard offer == nil else { throw AgentChannelError.broken }
            return (nil, nil)
        case .encrypted(let key, let vaultID):
            guard let key, let offer, isValid(offer), let vaultID = vaultID ?? offer.vaultID else {
                throw AgentChannelError.broken
            }
            let answer = try greeting(random)
            let keys = keys(key, vaultID: vaultID, server: offer.salt, client: answer.salt)
            return (answer, AgentChannel(sending: keys.toServer, receiving: keys.toClient))
        }
    }

    fileprivate static func greeting(_ random: any LockRandom) throws -> AgentChannelGreeting {
        let salt = random.bytes(saltLength)
        guard salt.count == saltLength else { throw AgentChannelError.broken }
        return AgentChannelGreeting(version: version, salt: Data(salt))
    }

    fileprivate static func isValid(_ greeting: AgentChannelGreeting) -> Bool {
        greeting.version == version && greeting.salt.count == saltLength
    }

    /// HKDF-SHA256 over the vault key, the salt `server salt | client salt`, one info string per direction.
    fileprivate static func keys(
        _ key: VaultKey, vaultID: String, server: Data, client: Data
    ) -> (toServer: SymmetricKey, toClient: SymmetricKey) {
        func derive(_ direction: String) -> SymmetricKey {
            HKDF<SHA256>.deriveKey(
                inputKeyMaterial: key.rootKey, salt: server + client,
                info: Data("N62 agent channel v1\n\(direction)\n\(vaultID)".utf8), outputByteCount: VaultKey.length)
        }
        return (derive("client to server"), derive("server to client"))
    }
}

/// What the server keeps between its greeting and the client's: its salt, good for one connection.
public final class AgentChannelOffer: @unchecked Sendable {
    /// What the server sends first.
    public let greeting: AgentChannelGreeting

    private let key: VaultKey
    private let vaultID: String
    private let lock = NSLock()
    private var isUsed = false

    fileprivate init(greeting: AgentChannelGreeting, key: VaultKey, vaultID: String) {
        self.greeting = greeting
        self.key = key
        self.vaultID = vaultID
    }

    /// The server's end of the channel from the client's greeting (nil: the client sent none). Once only: a second
    /// channel of the same salts would use the same keys and nonces again. The client has proved nothing yet:
    /// nothing is started before its first sealed message opened.
    public func accept(_ answer: AgentChannelGreeting?) throws -> AgentChannel {
        lock.lock()
        defer { lock.unlock() }
        guard !isUsed else { throw AgentChannelError.broken }
        isUsed = true
        guard let answer, AgentChannelHandshake.isValid(answer) else { throw AgentChannelError.broken }
        let keys = AgentChannelHandshake.keys(key, vaultID: vaultID, server: greeting.salt, client: answer.salt)
        return AgentChannel(sending: keys.toClient, receiving: keys.toServer)
    }
}

/// One end of an encrypted connection. The two directions have their own keys and counters and are used by their own
/// tasks.
///
/// A message is `version (1 B) | AES-256-GCM ciphertext | tag (16 B)`. The sequence number is not sent: both ends
/// count, and it is the nonce and part of the authenticated data, so a message that was replayed, reordered, left out
/// or changed does not open.
public struct AgentChannel: Sendable {
    /// Bytes a sealed message is longer than its content.
    public static let overhead = 1 + 16
    /// The WebSocket close code after any failure (policy violation), sent without a reason.
    public static let failureCloseCode: UInt16 = 1008

    public let sender: Sender
    public let receiver: Receiver

    init(sending: SymmetricKey, receiving: SymmetricKey) {
        sender = Sender(Direction(sending))
        receiver = Receiver(Direction(receiving))
    }

    /// Seals the messages this end sends. A class: a copy would count from the same number and use a nonce twice.
    public final class Sender: Sendable {
        private let direction: Direction

        fileprivate init(_ direction: Direction) { self.direction = direction }

        public func seal(_ message: Data) throws -> Data {
            try direction.next { key, nonce, aad in
                let box = try AES.GCM.seal(message, using: key, nonce: nonce, authenticating: aad)
                return Data([UInt8(AgentChannelHandshake.version)]) + box.ciphertext + box.tag
            }
        }
    }

    /// Opens the messages of the other end, in the order they were sealed.
    public final class Receiver: Sendable {
        private let direction: Direction

        fileprivate init(_ direction: Direction) { self.direction = direction }

        public func open(_ frame: Data) throws -> Data {
            try direction.next { key, nonce, aad in
                guard frame.count >= AgentChannel.overhead, frame.first == UInt8(AgentChannelHandshake.version) else {
                    throw AgentChannelError.broken
                }
                let box = try AES.GCM.SealedBox(
                    nonce: nonce, ciphertext: frame.dropFirst().dropLast(16), tag: frame.suffix(16))
                return try AES.GCM.open(box, using: key, authenticating: aad)
            }
        }
    }

    /// The key and the counter of one direction. After one failure it does nothing more.
    fileprivate final class Direction: @unchecked Sendable {
        private let key: SymmetricKey
        private let lock = NSLock()
        private var sequence: UInt64 = 0
        private var isBroken = false

        init(_ key: SymmetricKey) { self.key = key }

        func next(_ work: (SymmetricKey, AES.GCM.Nonce, Data) throws -> Data) throws -> Data {
            lock.lock()
            defer { lock.unlock() }
            guard !isBroken, sequence < .max else { throw AgentChannelError.broken }
            let number = withUnsafeBytes(of: sequence.bigEndian) { Data($0) }
            do {
                let nonce = try AES.GCM.Nonce(data: Data(count: 4) + number)
                let result = try work(key, nonce, Data("N62 agent frame v1\n".utf8) + number)
                sequence += 1
                return result
            } catch {
                isBroken = true
                throw AgentChannelError.broken
            }
        }
    }
}
