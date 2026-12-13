// This file imports swift-crypto (`Crypto`) on every platform, not CryptoKit: AES-GCM-SIV exists only there
// (`_CryptoExtras`). Keys cross the file boundary as bytes so that the types of the two libraries never meet.
import Crypto
import Foundation
@preconcurrency import _CryptoExtras

/// Deterministic authenticated encryption of one path component: AES-256-GCM-SIV (RFC 8452) with a constant nonce.
/// GCM-SIV is nonce-misuse resistant: sealing the same input twice gives the same output and reveals nothing but
/// that it is the same input, and different inputs never need different nonces. Nothing here is a primitive of our
/// own; the construction is the library's.
enum NameSIV {
    static let tagLength = 16

    static func seal(_ name: Data, key: Data, aad: Data) throws -> Data {
        let box = try AES.GCM._SIV.seal(
            name, using: SymmetricKey(data: key), nonce: AES.GCM._SIV.Nonce(data: Data(count: 12)),
            authenticating: aad)
        return box.ciphertext + box.tag
    }

    static func open(_ sealed: Data, key: Data, aad: Data) throws -> Data {
        guard sealed.count > tagLength else { throw VaultEncryptionError.invalidPath }
        let box = try AES.GCM._SIV.SealedBox(
            nonce: AES.GCM._SIV.Nonce(data: Data(count: 12)), ciphertext: sealed.dropLast(tagLength),
            tag: sealed.suffix(tagLength))
        return try AES.GCM._SIV.open(box, using: SymmetricKey(data: key), authenticating: aad)
    }
}
