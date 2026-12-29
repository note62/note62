import Foundation

/// The set of unlocked private keys of a vault in one unlocked session: the primary pair plus every retired pair that can be
/// reached from it through the chain of "sealed to the successor" keys. One password therefore opens all history.
public struct LockSession: Sendable {
    /// The pair used for new encryption.
    public let primary: UnlockedKey
    private let files: [LockKeyFile]
    private var keys: [String: UnlockedKey]

    /// Kids of key files that could not be opened (corrupt, or their successor is not unlocked).
    /// Always exactly the files of the session that have no unlocked key.
    public var unavailableKids: [String] {
        Set(files.map(\.kid)).subtracting(keys.keys).sorted()
    }

    /// Kids of all unlocked pairs (always includes the primary).
    public var knownKids: Set<String> { Set(keys.keys) }

    /// - Parameters:
    ///   - primary: the unlocked primary pair.
    ///   - keyFiles: all key files of the vault (including the primary's and retired ones).
    public init(primary: UnlockedKey, keyFiles: [LockKeyFile]) {
        self.primary = primary
        self.files = keyFiles
        self.keys = [primary.kid: primary]
        resolve()
    }

    /// Fixed point: a retired pair opens once its successor is open; chains of any length terminate
    /// (every pass that makes progress opens one more file).
    private mutating func resolve() {
        var progress = true
        while progress {
            progress = false
            for file in files where keys[file.kid] == nil {
                if let key = LockSession.open(file, keys: keys) {
                    keys[file.kid] = key
                    progress = true
                }
            }
        }
    }

    private static func open(_ file: LockKeyFile, keys: [String: UnlockedKey]) -> UnlockedKey? {
        guard let successorKid = file.retired?.successor, let successor = keys[successorKid] else { return nil }
        return try? file.unlock(withSuccessor: successor)
    }

    /// Adds a pair unlocked separately (for example a concurrently created pair with a different password).
    /// The session is re-resolved: the pair leaves `unavailableKids`, and retired pairs waiting for it open.
    /// The primary pair cannot be replaced.
    public func adding(_ key: UnlockedKey) -> LockSession {
        guard key.kid != primary.kid, keys[key.kid] == nil else { return self }
        var copy = self
        copy.keys[key.kid] = key
        copy.resolve()
        return copy
    }

    /// Public key for new encryption (always the primary pair).
    public var encryptionKey: LockPublicKey { primary.publicKey }

    /// Decrypts a locked file with whichever pair in the session it was encrypted for.
    public func decrypt(_ data: Data) throws -> Data {
        let kid = try LockedFile.keyID(of: data)
        // A hybrid file on a device without X-Wing is reported as such, not as a missing key.
        try LockedFile.suite(of: data).requireSupport()
        guard let key = keys[kid] else { throw LockError.keyUnavailable(kid) }
        return try LockedFile.decrypt(data, with: key)
    }

    /// Re-wraps a file encrypted for a retired pair to the primary pair (ciphertext unchanged). A hybrid file is never
    /// moved to a classical primary pair (``LockError/downgradeRefused``).
    public func migrate(_ data: Data) throws -> Data {
        let kid = try LockedFile.keyID(of: data)
        if kid == primary.kid { return data }
        let suite = try LockedFile.suite(of: data)
        if suite == .hybrid && primary.suite == .classical { throw LockError.downgradeRefused }
        try suite.requireSupport()
        guard let key = keys[kid] else { throw LockError.keyUnavailable(kid) }
        return try LockedFile.rewrap(data, with: key, to: primary.publicKey)
    }
}

/// `.note62/locked.json`: names the primary key pair. The pair files themselves are `.note62/lock-keys/<kid>.json`.
public struct LockedIndex: Codable, Sendable, Equatable {
    public static let currentVersion = 1

    public let version: Int
    public let primaryKid: String

    public init(primaryKid: String) throws {
        guard LockBytes.isValidKeyID(primaryKid) else { throw LockError.invalidKeyID }
        self.version = LockedIndex.currentVersion
        self.primaryKid = primaryKid
    }

    /// Decoding validates the version and the key ID.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let version = try container.decode(Int.self, forKey: .version)
        guard version == LockedIndex.currentVersion else { throw LockError.invalidKeyFile("locked.json version") }
        try self.init(primaryKid: container.decode(String.self, forKey: .primaryKid))
    }

    private enum CodingKeys: String, CodingKey {
        case version, primaryKid
    }
}

/// Device-local cache of the unlocked private key (implemented by the app with the Keychain:
/// `kSecAttrAccessibleWhenUnlockedThisDeviceOnly` and `SecAccessControl` with `.biometryCurrentSet`). LockKit only defines the protocol.
public protocol LockDeviceKeyStore: Sendable {
    /// Stores the raw private key of `kid`, replacing any existing value.
    func store(rawPrivateKey: Data, kid: String) async throws
    /// Returns the cached key or `nil` (also after the biometry set changed and the item was invalidated). Throws
    /// ``LockDeviceKeyCancelled`` when the person cancelled.
    func load(kid: String) async throws -> Data?
    func remove(kid: String) async throws
    /// Whether a key of `kid` is stored; never asks the person for anything.
    func holds(kid: String) async -> Bool
}

/// The person cancelled the question for the biometry.
public struct LockDeviceKeyCancelled: Error {
    public init() {}
}

extension LockDeviceKeyStore {
    /// A store that cannot tell: loading finds out.
    public func holds(kid: String) async -> Bool { true }
}

/// Biometric (Face ID / Touch ID / Apple Watch) gate, implemented by the app with LocalAuthentication.
public protocol LockBiometricAuthenticator: Sendable {
    var isAvailable: Bool { get }
    /// Throws when the user cancels or the evaluation fails. The password path always remains available.
    func authenticate(reason: String) async throws
}
