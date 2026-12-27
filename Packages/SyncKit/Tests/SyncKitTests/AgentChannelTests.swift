import Foundation
import LockKit
import Testing

@testable import SyncKit

private let vaultID = "vault-test"

private func key(_ first: UInt8 = 0) throws -> VaultKey {
    try VaultKey(rawBytes: Data((0..<32).map { first &+ UInt8($0) }))
}

/// Bytes of one value, so that a test chooses the salts.
private struct FixedRandom: LockRandom {
    let byte: UInt8

    func bytes(_ count: Int) -> [UInt8] { [UInt8](repeating: byte, count: count) }
}

/// Both ends of one connection after the handshake.
private func connect(
    server: AgentChannelSecurity, client: AgentChannelSecurity, serverSalt: UInt8 = 0x11, clientSalt: UInt8 = 0x22
) throws -> (server: AgentChannel?, client: AgentChannel?) {
    let offer = try AgentChannelHandshake.offer(server, random: FixedRandom(byte: serverSalt))
    let answer = try AgentChannelHandshake.answer(offer?.greeting, client, random: FixedRandom(byte: clientSalt))
    return (try offer?.accept(answer.answer), answer.channel)
}

private func ends(serverSalt: UInt8 = 0x11, clientSalt: UInt8 = 0x22) throws -> (AgentChannel, AgentChannel) {
    let security = AgentChannelSecurity.encrypted(key: try key(), vaultID: vaultID)
    let both = try connect(server: security, client: security, serverSalt: serverSalt, clientSalt: clientSalt)
    return (try #require(both.server), try #require(both.client))
}

private func isBroken(_ work: () throws -> Void) -> Bool {
    do {
        try work()
        return false
    } catch {
        return error as? AgentChannelError == .broken
    }
}

private let message = Data(#"{"jsonrpc":"2.0","method":"session/prompt"}"#.utf8)

@Suite struct AgentChannelTests {
    @Test func messagesGoBothWaysInOrder() throws {
        let (server, client) = try ends()
        for text in [message, Data(), Data(repeating: 7, count: 200_000)] {
            let up = try client.sender.seal(text)
            #expect(up.count == text.count + AgentChannel.overhead)
            #expect(try server.receiver.open(up) == text)
            #expect(try client.receiver.open(server.sender.seal(text)) == text)
        }
        let frame = try client.sender.seal(message)
        #expect(frame.range(of: Data("jsonrpc".utf8)) == nil)
    }

    @Test(arguments: [0, 1, 20, -1]) func aChangedByteIsRefused(position: Int) throws {
        let (server, client) = try ends()
        var frame = try client.sender.seal(message)
        let index = position < 0 ? frame.count + position : position
        frame[index] ^= 1
        #expect(isBroken { _ = try server.receiver.open(frame) })
    }

    @Test func aShortFrameIsRefused() throws {
        for count in [0, 1, AgentChannel.overhead - 1] {
            let (server, _) = try ends()
            #expect(isBroken { _ = try server.receiver.open(Data(repeating: 1, count: count)) })
        }
    }

    @Test func aReplayedReorderedOrDroppedMessageIsRefused() throws {
        let (server, client) = try ends()
        let first = try client.sender.seal(message)
        _ = try server.receiver.open(first)
        #expect(isBroken { _ = try server.receiver.open(first) })

        let (other, sender) = try ends()
        _ = try sender.sender.seal(message)
        let second = try sender.sender.seal(message)
        #expect(isBroken { _ = try other.receiver.open(second) })
    }

    @Test func afterOneFailureNothingMoreOpens() throws {
        let (server, client) = try ends()
        let good = try client.sender.seal(message)
        #expect(isBroken { _ = try server.receiver.open(Data(repeating: 1, count: 40)) })
        #expect(isBroken { _ = try server.receiver.open(good) })
    }

    @Test func aMessageDoesNotOpenInTheOtherDirection() throws {
        let (_, client) = try ends()
        let frame = try client.sender.seal(message)
        #expect(isBroken { _ = try client.receiver.open(frame) })
    }

    /// A recording of one connection is of no use in another: each side brings a new salt.
    @Test(arguments: [(UInt8(0x33), UInt8(0x22)), (UInt8(0x11), UInt8(0x33))])
    func aMessageOfAnotherConnectionIsRefused(salts: (UInt8, UInt8)) throws {
        let (_, client) = try ends()
        let recorded = try client.sender.seal(message)
        let (server, _) = try ends(serverSalt: salts.0, clientSalt: salts.1)
        #expect(isBroken { _ = try server.receiver.open(recorded) })
    }

    @Test func anotherKeyOrVaultOpensNothing() throws {
        let security = AgentChannelSecurity.encrypted(key: try key(), vaultID: vaultID)
        for other in [
            AgentChannelSecurity.encrypted(key: try key(1), vaultID: vaultID),
            .encrypted(key: try key(), vaultID: "another"),
        ] {
            let both = try connect(server: security, client: other)
            let frame = try #require(both.client).sender.seal(message)
            let server = try #require(both.server)
            #expect(isBroken { _ = try server.receiver.open(frame) })
        }
    }

    @Test func aVaultWithoutEncryptedTransferStaysPlain() throws {
        let both = try connect(server: .plain, client: .plain)
        #expect(both.server == nil)
        #expect(both.client == nil)
    }

    @Test func theClientDoesNotFallBack() throws {
        let security = AgentChannelSecurity.encrypted(key: try key(), vaultID: vaultID)
        // The server, or somebody in the middle, offers nothing.
        #expect(isBroken { _ = try AgentChannelHandshake.answer(nil, security) })
        // The account is encrypted and the key cannot be had.
        let offer = try #require(try AgentChannelHandshake.offer(security)).greeting
        let locked = AgentChannelSecurity.encrypted(key: nil, vaultID: vaultID)
        #expect(isBroken { _ = try AgentChannelHandshake.answer(offer, locked) })
        // A client without encrypted transfer does not talk in the clear to a server that asks for it.
        #expect(isBroken { _ = try AgentChannelHandshake.answer(offer, .plain) })
    }

    @Test func theServerDoesNotFallBack() throws {
        let security = AgentChannelSecurity.encrypted(key: try key(), vaultID: vaultID)
        let offer = try #require(try AgentChannelHandshake.offer(security))
        #expect(isBroken { _ = try offer.accept(nil) })
        let locked = AgentChannelSecurity.encrypted(key: nil, vaultID: vaultID)
        #expect(isBroken { _ = try AgentChannelHandshake.offer(locked) })
        #expect(try AgentChannelHandshake.offer(.plain) == nil)
    }

    @Test func anOfferIsAcceptedOnce() throws {
        let security = AgentChannelSecurity.encrypted(key: try key(), vaultID: vaultID)
        let offer = try #require(try AgentChannelHandshake.offer(security))
        let answer = try AgentChannelHandshake.answer(offer.greeting, security).answer
        _ = try offer.accept(answer)
        #expect(isBroken { _ = try offer.accept(answer) })
    }

    @Test func aSliceOfABufferOpens() throws {
        let (server, client) = try ends()
        let frame = try client.sender.seal(message)
        let buffer = Data([9, 9, 9]) + frame
        #expect(try server.receiver.open(buffer[3...]) == message)
    }

    @Test func anUnknownVersionOrASaltOfAnotherLengthIsRefused() throws {
        let security = AgentChannelSecurity.encrypted(key: try key(), vaultID: vaultID)
        let salt = Data(repeating: 1, count: 32)
        for bad in [
            AgentChannelGreeting(version: 2, salt: salt), AgentChannelGreeting(version: 0, salt: salt),
            AgentChannelGreeting(version: 1, salt: Data(repeating: 1, count: 31)),
        ] {
            #expect(isBroken { _ = try AgentChannelHandshake.answer(bad, security) })
            let offer = try #require(try AgentChannelHandshake.offer(security))
            #expect(isBroken { _ = try offer.accept(bad) })
        }
    }

    @Test func theGreetingIsSmallJSON() throws {
        let greeting = AgentChannelGreeting(version: 1, salt: Data(repeating: 0, count: 32))
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let text = try #require(String(bytes: try encoder.encode(greeting), encoding: .utf8))
        #expect(text == #"{"salt":"AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=","version":1}"#)
        #expect(try JSONDecoder().decode(AgentChannelGreeting.self, from: Data(text.utf8)) == greeting)
    }

    /// The same bytes on macOS (CryptoKit) and Linux (swift-crypto): key 00…1f, vault `vault-test`, the salt of the
    /// server 32 × 0x11, of the client 32 × 0x22.
    @Test func theFixedVectorOfADR0014() throws {
        let (server, client) = try ends()
        let up = [try client.sender.seal(Data("ping".utf8)), try client.sender.seal(Data("ping".utf8))]
        let down = try server.sender.seal(Data("pong".utf8))
        // Computed by `Vectors/vectors.py`, an implementation independent of this code.
        let expected = [
            "013ae9d2fee6b90077a6228a2d4e1f27a39e7834ba", "01f3f305871279f9f16a2e1075ca8c98c02ac271ae",
            "0131fe5e6784e0e46524cbceb291477a6bcbeb5591",
        ]
        #expect((up + [down]).map(hex) == expected)
    }

    private func hex(_ data: Data) -> String {
        data.map { String(format: "%02x", $0) }.joined()
    }
}
