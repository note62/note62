import Foundation

#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif

/// The byte-level format of an encrypted file and of an encrypted name (`docs/adr/0007-sifrovani-vaultu.md`).
/// Only primitives of CryptoKit / swift-crypto are used: AES-256-GCM, HMAC-SHA256, HKDF-SHA256.
///
/// File on the server:
/// ```
/// "N62E" | version (1 byte) | salt (32 B) | AES-256-GCM ciphertext | tag (16 B)
/// ```
/// The content key is `HKDF(vault key, salt)`, unique for every write, so the GCM nonce is a constant (zero).
/// The AAD is `"N62E 1\n" + path`: a file moved to another path on the server does not open.
enum VaultCrypto {
    static let fileMagic = Data("N62E".utf8)
    static let fileVersion: UInt8 = 1
    static let saltLength = 32
    static let tagLength = 16
    static let headerLength = 4 + 1 + saltLength
    /// Bytes an encrypted file is larger than its content.
    static let fileOverhead = headerLength + tagLength
    static let nameNonceLength = 12

    // MARK: Content

    static func encryptFile(_ plain: Data, path: String, key: VaultKey, salt: Data) throws -> Data {
        guard salt.count == saltLength else { throw VaultEncryptionError.randomSourceFailure }
        let sealed = try AES.GCM.seal(
            plain, using: key.contentKey(salt: salt), nonce: AES.GCM.Nonce(data: Data(count: 12)),
            authenticating: fileAAD(path))
        var out = Data(capacity: fileOverhead + plain.count)
        out.append(fileMagic)
        out.append(fileVersion)
        out.append(salt)
        out.append(sealed.ciphertext)
        out.append(sealed.tag)
        return out
    }

    /// Opens a file for `path`. Any failure (not ours, truncated, modified, written for another path) is
    /// ``VaultEncryptionError/corrupted(path:)``, except a newer format version.
    static func decryptFile(_ data: Data, path: String, key: VaultKey) throws -> Data {
        let bytes = Data(data)  // indices from 0
        guard bytes.count >= fileOverhead, bytes.prefix(4) == fileMagic else {
            throw VaultEncryptionError.corrupted(path: path)
        }
        let version = bytes[4]
        guard version == fileVersion else {
            throw version > fileVersion ? VaultEncryptionError.unsupportedVersion(Int(version)) : .corrupted(path: path)
        }
        let salt = bytes.subdata(in: 5..<headerLength)
        let ciphertext = bytes.subdata(in: headerLength..<(bytes.count - tagLength))
        let tag = bytes.subdata(in: (bytes.count - tagLength)..<bytes.count)
        do {
            let box = try AES.GCM.SealedBox(
                nonce: AES.GCM.Nonce(data: Data(count: 12)), ciphertext: ciphertext, tag: tag)
            return try AES.GCM.open(box, using: key.contentKey(salt: salt), authenticating: fileAAD(path))
        } catch {
            throw VaultEncryptionError.corrupted(path: path)
        }
    }

    static func plainSize(ofEncrypted size: Int64) -> Int64? {
        size >= Int64(fileOverhead) ? size - Int64(fileOverhead) : nil
    }

    private static func fileAAD(_ path: String) -> Data { Data("N62E 1\n\(path)".utf8) }

    // MARK: Names

    /// Encrypts one name deterministically (so the same path always has the same name on the server, which listing,
    /// moves and change cursors need). The nonce is the HMAC of the parent path and the name, which makes this a
    /// synthetic-IV construction: equal input gives equal output, different input a different nonce. The parent path
    /// is also authenticated, so a name taken from another folder does not open.
    ///
    /// Token: Base64URL (no padding) of `nonce (12 B) | ciphertext | tag (16 B)`.
    static func encryptComponent(_ component: String, parent: String, key: VaultKey) throws -> String {
        let name = Data(component.utf8)
        guard !name.isEmpty, !name.contains(0), !parent.utf8.contains(0) else { throw VaultEncryptionError.invalidPath }
        guard name.count <= SyncEncryptionLimits.maximumNameBytes else {
            throw VaultEncryptionError.nameTooLong(component)
        }
        let aad = nameAAD(parent)
        let nonce = syntheticNonce(name: name, aad: aad, key: key)
        let sealed = try AES.GCM.seal(
            name, using: key.nameEncryptionKey, nonce: AES.GCM.Nonce(data: nonce), authenticating: aad)
        return Base64URL.encode(nonce + sealed.ciphertext + sealed.tag)
    }

    static func decryptComponent(_ token: String, parent: String, key: VaultKey) throws -> String {
        guard let bytes = Base64URL.decode(token), bytes.count > nameNonceLength + tagLength else {
            throw VaultEncryptionError.invalidPath
        }
        let nonce = bytes.prefix(nameNonceLength)
        let ciphertext = bytes.dropFirst(nameNonceLength).dropLast(tagLength)
        let tag = bytes.suffix(tagLength)
        let aad = nameAAD(parent)
        let name: Data
        do {
            let box = try AES.GCM.SealedBox(
                nonce: AES.GCM.Nonce(data: nonce), ciphertext: ciphertext, tag: tag)
            name = try AES.GCM.open(box, using: key.nameEncryptionKey, authenticating: aad)
        } catch {
            throw VaultEncryptionError.invalidPath
        }
        // The nonce is a function of the name: another valid nonce for the same name is not an encoding we produce.
        guard Data(nonce) == syntheticNonce(name: name, aad: aad, key: key),
            let component = String(data: name, encoding: .utf8)
        else {
            throw VaultEncryptionError.invalidPath
        }
        return component
    }

    /// `a/b/c` as the names of its components, each bound to the path above it.
    static func encryptPath(_ path: String, key: VaultKey) throws -> String {
        var parent = ""
        var tokens: [String] = []
        for component in path.split(separator: "/", omittingEmptySubsequences: false).map(String.init) {
            tokens.append(try encryptComponent(component, parent: parent, key: key))
            parent = parent.isEmpty ? component : parent + "/" + component
        }
        return tokens.joined(separator: "/")
    }

    static func decryptPath(_ path: String, key: VaultKey) throws -> String {
        var parent = ""
        for token in path.split(separator: "/", omittingEmptySubsequences: false).map(String.init) {
            let component = try decryptComponent(token, parent: parent, key: key)
            parent = parent.isEmpty ? component : parent + "/" + component
        }
        return parent
    }

    private static func nameAAD(_ parent: String) -> Data { Data("N62N 1\n\(parent)".utf8) }

    private static func syntheticNonce(name: Data, aad: Data, key: VaultKey) -> Data {
        var message = aad
        message.append(0)
        message.append(name)
        let mac = HMAC<SHA256>.authenticationCode(for: message, using: key.nameAuthenticationKey)
        return Data(mac.prefix(nameNonceLength))
    }
}

/// Base64URL without padding, strict: only the canonical spelling is accepted.
enum Base64URL {
    static func encode(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    static func decode(_ text: String) -> Data? {
        guard text.utf8.allSatisfy({ isAlphabet($0) }) else { return nil }
        var base64 = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        base64 += String(repeating: "=", count: (4 - base64.count % 4) % 4)
        guard let data = Data(base64Encoded: base64), encode(data) == text else { return nil }
        return data
    }

    private static func isAlphabet(_ byte: UInt8) -> Bool {
        (byte >= 0x30 && byte <= 0x39) || (byte >= 0x41 && byte <= 0x5A) || (byte >= 0x61 && byte <= 0x7A)
            || byte == 0x2D || byte == 0x5F
    }
}
