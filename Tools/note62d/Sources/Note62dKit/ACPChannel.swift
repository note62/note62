import Foundation
import HummingbirdWebSocket
import NIOCore
import SyncKit

/// The connection of a remote agent as the session sees it: texts in and out, plain or sealed (ADR 0014). With the
/// encrypted transport every message after the two greetings is a sealed binary frame, and nothing else is taken.
struct ACPWire: Sendable {
    /// The request header of a client that can seal the messages.
    static let encryptionHeader = "X-Note62-ACP-Encryption"
    /// The first and only message to a client that does not fit the vault (an app without the encryption, or one that
    /// expects it of a vault without it): a hello of another version, which every client of the protocol reports as
    /// "another version" and does not try again.
    static let incompatibleHello = #"{"event":"hello","protocol":2,"encryption":"required"}"#

    /// Nil for a plain connection.
    let channel: AgentChannel?

    /// The longest frame of a message of the longest allowed content.
    var maxFrameBytes: Int {
        ACPConfiguration.maxMessageBytes + (channel == nil ? 0 : AgentChannel.overhead)
    }

    /// The reason of a close for breaking the rules; an encrypted connection says none.
    func reason(_ text: String) -> String { channel == nil ? String(text.prefix(100)) : "" }

    func send(_ text: String, _ outbound: WebSocketOutboundWriter) async throws {
        guard let channel else { return try await outbound.write(.text(text)) }
        try await outbound.write(.binary(ByteBuffer(bytes: try channel.sender.seal(Data(text.utf8)))))
    }

    enum Received {
        case text(String)
        /// A binary frame of a plain connection, which the server has always passed over.
        case ignored
    }

    /// The text of a message of the client. Throws ``AgentChannelError`` on an encrypted connection for whatever is
    /// not the next sealed message: there is no way back to plain text.
    func receive(_ message: WebSocketMessage) throws -> Received {
        switch (message, channel) {
        case (.text(let text), nil):
            return .text(text)
        case (.binary, nil):
            return .ignored
        case (.binary(let buffer), let channel?):
            let content = try channel.receiver.open(Data(buffer.readableBytesView))
            guard let text = String(bytes: content, encoding: .utf8) else { throw AgentChannelError.broken }
            return .text(text)
        case (.text, _?):
            throw AgentChannelError.broken
        }
    }

    /// The server's part of the handshake: its offer in the clear, then the client's greeting.
    /// - Returns: nil when the client went away. Throws for a greeting that is not one.
    static func handshake(
        _ security: AgentChannelSecurity, _ iterator: inout WebSocketInboundMessageStream.AsyncIterator,
        _ outbound: WebSocketOutboundWriter
    ) async throws -> ACPWire? {
        guard let offer = try AgentChannelHandshake.offer(security) else { return ACPWire(channel: nil) }
        guard let greeting = String(bytes: try JSONEncoder().encode(offer.greeting), encoding: .utf8) else {
            throw AgentChannelError.broken
        }
        try await outbound.write(.text(greeting))
        guard let message = try await iterator.next() else { return nil }
        guard case .text(let text) = message,
            let answer = try? JSONDecoder().decode(AgentChannelGreeting.self, from: Data(text.utf8))
        else { throw AgentChannelError.broken }
        return ACPWire(channel: try offer.accept(answer))
    }
}
