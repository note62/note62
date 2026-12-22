import Foundation
import Testing

@_spi(Testing) @testable import LockKit

/// Known-answer tests. Every value below was also computed (or, for the HPKE wrap, opened) by an independent implementation
/// (Python `hashlib` / `cryptography`, HPKE written from RFC 9180); see `Packages/LockKit/README.md`.
@Suite struct VectorTests {
    static let kid = "n62-test-vector"
    /// X25519 private key 0x01 ... 0x20 (test only).
    static let privateKey = Data((1...32).map { UInt8($0) })
    static let publicKeyBase64 = "B6N8vBQgk8i3VdwbEOhstCY3StFqqFPtC9/AsrhtHHw="
    static let plaintext = Data("Note62 test vector\n".utf8)

    // A complete locked file produced by LockKit (the HPKE ephemeral key is random, so the file is stored, not regenerated).
    // swiftlint:disable line_length
    static let lockedFile = """
        N62LOCK 1
        {"alg":"AES-256-GCM","kid":"n62-test-vector","wrap":"HPKE-X25519","encKey":"q+2dHa3MHzHi5vA2fECkaUtk95k/ZTIFBolAnDOCKSDUFZ/WB+F4QjsiPGcfRfbXYzJUuodc3NIuhfDF/S0/eB5EP1ygdOLeV4B5NyqZuNk=","nonce":"oKGio6Slpqeoqaqr"}
        qHcISHP5IssHFvPzcR+jqh/eU5s/xC+X07McawI9oVtZlVM=
        """
    // swiftlint:enable line_length

    static var identity: LockKeyFile.Identity {
        LockKeyFile.Identity(kid: kid, publicKey: Data(base64Encoded: publicKeyBase64) ?? Data())
    }

    @Test func publicKeyOfTheFixedPrivateKey() throws {
        let key = try UnlockedKey(kid: Self.kid, rawPrivateKey: Self.privateKey)
        #expect(key.publicKey.rawRepresentation.base64EncodedString() == Self.publicKeyBase64)
    }

    @Test func storedVectorFileDecryptsToTheKnownPlaintext() throws {
        let key = try UnlockedKey(kid: Self.kid, rawPrivateKey: Self.privateKey)
        let data = Data((Self.lockedFile + "\n").utf8)
        #expect(try LockedFile.keyID(of: data) == Self.kid)
        #expect(try key.decrypt(data) == Self.plaintext)
    }

    /// A key pair file of the classical suite as older versions wrote it (version 1, no `suite`): the password wrap is
    /// the one of `passwordWrapWithFixedInputs`.
    static let keyFileJSON = #"""
        {
          "createdAt" : "2027-01-15T08:00:00Z",
          "kid" : "n62-test-vector",
          "passwordWrap" : {
            "kdf" : {
              "alg" : "Argon2id",
              "iterations" : 5,
              "memoryKiB" : 8,
              "parallelism" : 1,
              "salt" : "EBESExQVFhcYGRobHB0eHw=="
            },
            "wrap" : {
              "ciphertext" : "slg/1ZcLzK0vxsdCa/+m+Gqn+uC9jldXKYTIhkRXTSjc/Rmon/6Qzne6/zUGHhv5",
              "nonce" : "sLGys7S1tre4ubq7"
            }
          },
          "publicKey" : "B6N8vBQgk8i3VdwbEOhstCY3StFqqFPtC9/AsrhtHHw=",
          "version" : 1
        }
        """#

    @Test func storedClassicalKeyPairStillOpensItsNotes() throws {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let file = try decoder.decode(LockKeyFile.self, from: Data(Self.keyFileJSON.utf8))
        #expect(file.suite == .classical)
        let key = try file.unlock(password: "pw", policy: Fixtures.policy)
        #expect(try key.decrypt(Data((Self.lockedFile + "\n").utf8)) == Self.plaintext)
    }

    @Test func contentLayerWithFixedKeyAndNonce() throws {
        // data key 00 01 ... 1f, nonce a0 ... ab
        let random = ScriptedRandom([(0..<32).map { UInt8($0) }, (0..<12).map { UInt8(0xA0 + $0) }])
        let key = try UnlockedKey(kid: Self.kid, rawPrivateKey: Self.privateKey)
        let locked = try LockedFile.encrypt(Self.plaintext, to: key.publicKey, random: random)
        let parts = lines(of: locked)
        #expect(text(parts[0]) == "N62LOCK 1")
        let meta = try #require(try JSONSerialization.jsonObject(with: parts[1]) as? [String: String])
        #expect(meta["nonce"] == "oKGio6Slpqeoqaqr")
        #expect(meta["kid"] == Self.kid)
        #expect(text(parts[2]) == "qHcISHP5IssHFvPzcR+jqh/eU5s/xC+X07McawI9oVtZlVM=")
        #expect(try key.decrypt(locked) == Self.plaintext)
    }

    @Test func passwordWrapWithFixedInputs() throws {
        let kdf = KDFParameters.argon2id(
            timeCost: 5, memoryKiB: 8, parallelism: 1, salt: Data((0x10..<0x20).map { UInt8($0) }))
        let nonce = (0..<12).map { UInt8(0xB0 + $0) }
        let wrap = try LockKeyFile.makePasswordWrap(
            secret: Self.privateKey, identity: Self.identity,
            key: kdf.deriveKey(password: "pw", policy: Fixtures.policy),
            kdf: kdf, random: ScriptedRandom([nonce]))
        #expect(wrap.wrap.nonce == Data(nonce))
        #expect(
            wrap.wrap.ciphertext.base64EncodedString()
                == "slg/1ZcLzK0vxsdCa/+m+Gqn+uC9jldXKYTIhkRXTSjc/Rmon/6Qzne6/zUGHhv5")
        // Argon2id t = 5, m = 8 KiB, p = 1, password pw, salt 10 ... 1f: the same tag from `openssl kdf ... ARGON2ID`.
        let derived = try kdf.deriveKey(password: "pw", policy: Fixtures.policy)
        #expect(
            derived.withUnsafeBytes { Data($0) }.hexString
                == "e9cd84cab5cfc7941c351d01aec7cbf48a01b5aa21f9d11b217cc1c51ec0ad30")
    }

    @Test func recoveryWrapWithFixedInputs() throws {
        let zeros = try RecoveryKey(entropy: Data(repeating: 0, count: 32))
        let nonce = (0..<12).map { UInt8(0xB0 + $0) }
        let wrap = try LockKeyFile.makeRecoveryWrap(
            secret: Self.privateKey, identity: Self.identity, key: zeros, random: ScriptedRandom([nonce]))
        #expect(
            wrap.ciphertext.base64EncodedString()
                == "Z+0xnWBhGcB6r48JA+LinknDQFCc7EG+wxJyEHeXphqWwkASf1XH29eUXVwAuR7M")
    }
}

extension Data {
    var hexString: String { map { String(format: "%02x", $0) }.joined() }
}
