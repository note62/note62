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
        guard bytes.count >= fileOverhead, bytes.prefix(4).elementsEqual(fileMagic) else {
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
    /// moves and change cursors need) with AES-256-GCM-SIV (``NameSIV``). The path above the name is authenticated,
    /// so a token taken from another folder does not open, and the same name in two folders gives two tokens.
    ///
    /// Token: Base64URL (no padding) of `ciphertext | tag (16 B)`.
    static func encryptComponent(_ component: String, parent: String, key: VaultKey) throws -> String {
        let name = Data(component.utf8)
        guard isUsable(component), !parent.utf8.contains(0) else { throw VaultEncryptionError.invalidPath }
        guard name.count <= SyncEncryptionLimits.maximumNameBytes else {
            throw VaultEncryptionError.nameTooLong(component)
        }
        let sealed = try NameSIV.seal(name, key: key.nameKeyBytes, aad: nameAAD(parent))
        return Base64URL.encode(sealed)
    }

    static func decryptComponent(_ token: String, parent: String, key: VaultKey) throws -> String {
        guard let bytes = Base64URL.decode(token) else { throw VaultEncryptionError.invalidPath }
        do {
            let name = try NameSIV.open(bytes, key: key.nameKeyBytes, aad: nameAAD(parent))
            guard let component = String(data: name, encoding: .utf8), isUsable(component) else {
                throw VaultEncryptionError.invalidPath
            }
            return component
        } catch {
            throw VaultEncryptionError.invalidPath
        }
    }

    /// `a/b/c` as the names of its components, each bound to the path above it.
    /// A path that is not in NFC is refused: the engine's paths are NFC, and a name made from another spelling would
    /// never come back in the listing.
    static func encryptPath(_ path: String, key: VaultKey) throws -> String {
        guard path.unicodeScalars.elementsEqual(path.precomposedStringWithCanonicalMapping.unicodeScalars) else {
            throw VaultEncryptionError.invalidPath
        }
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

    /// A name the engine can have: not empty, not `.` or `..`, no `/` and no NUL (a decrypted name is never trusted
    /// to be a safe path component only because it authenticated).
    private static func isUsable(_ component: String) -> Bool {
        !component.isEmpty && component != "." && component != ".." && !component.utf8.contains(0)
            && !component.contains("/")
    }

    private static func nameAAD(_ parent: String) -> Data { Data("N62N 1\n\(parent)".utf8) }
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

    static func isAlphabet(_ byte: UInt8) -> Bool {
        (byte >= 0x30 && byte <= 0x39) || (byte >= 0x41 && byte <= 0x5A) || (byte >= 0x61 && byte <= 0x7A)
            || byte == 0x2D || byte == 0x5F
    }
}
