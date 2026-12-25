import AgentKit
import Foundation
import SyncKit

#if canImport(Security)
import Security
#endif

/// Why the encryption of an account cannot be set up, opened or changed, in terms the settings can explain. It
/// carries no password, no key and no file content.
public enum SyncEncryptionProblem: Error, Equatable, Sendable {
    /// The password is too short or too uniform (``SyncEncryptionPassword``).
    case weakPassword
    case passwordsDiffer
    /// The user did not confirm that they know a lost password cannot be recovered.
    case lossNotAcknowledged
    /// Encryption is set up on an account whose synchronization is off: a running plain one would have uploaded
    /// the vault readable to the new server first.
    case turnOffFirst
    /// The recovery key of the vault may never have been saved: the user has to decide before the synchronization
    /// goes on.
    case recoveryKeyNotConfirmed
    case wrongPassword
    case wrongRecoveryKey
    /// The words are not a recovery key (wrong count, an unknown word, a bad checksum).
    case invalidRecoveryKey
    case noRecoveryKey
    /// The server already holds files: encryption can only be set up on an empty one (ADR 0007, "K POTVRZENÍ").
    case serverNotEmpty
    /// The server is not an encrypted vault (no header), but this account says it is.
    case serverNotEncrypted
    /// The server holds an encrypted vault, but this device has no key for it: the password is needed.
    case passwordRequired
    /// Another device changed the header at the same time; nothing was lost, try again.
    case headerChanged
    /// The server could not be asked (offline, refused); the text is the technical detail, never a secret.
    case unreachable(String)
    /// Anything else the encryption layer refused; the text is its own description (it holds no secret).
    case other(String)

    init(_ error: VaultEncryptionError) {
        switch error {
        case .wrongPassword: self = .wrongPassword
        case .wrongRecoveryKey: self = .wrongRecoveryKey
        case .noRecoveryKey: self = .noRecoveryKey
        case .remoteNotEmpty: self = .serverNotEmpty
        // A listing without the header (the server stopped presenting the vault, or the store was reset): the same
        // for the user, nothing readable is uploaded.
        case .remoteNotEncrypted, .headerMissing: self = .serverNotEncrypted
        // Another vault now sits on the server (it was set up again, or this device lost a race to set it up): the
        // key of this device is of no use, only the password of the vault that is there now.
        case .remoteIsEncrypted, .keyDoesNotMatch, .vaultChanged, .alreadyEncrypted: self = .passwordRequired
        case .headerChanged: self = .headerChanged
        case .emptyPassword: self = .weakPassword
        default: self = .other(error.description)
        }
    }
}

/// What a server holds, as far as encryption goes.
public enum RemoteEncryptionState: Sendable, Equatable {
    /// An encrypted vault of Note62: a password (or a key) is needed.
    case encrypted
    /// Nothing at all: encryption can be set up.
    case empty
    /// Files without the header of an encrypted vault: encryption cannot be set up on it.
    case plainWithFiles
}

/// The password of an encrypted vault: what the app accepts when one is set. The header is public to the server, so
/// only a good password (and the KDF cost) protects it from guessing offline (ADR 0007).
public enum SyncEncryptionPassword {
    public static let minimumLength = 12

    /// At least ``minimumLength`` characters and not only a few different ones (`aaaaaaaaaaaa`). A passphrase of
    /// words passes; the length counts characters as the user sees them.
    public static func isAcceptable(_ password: String) -> Bool {
        let normalized = password.precomposedStringWithCanonicalMapping
        return normalized.count >= minimumLength && Set(normalized).count >= 5
    }
}

/// What turns the raw adapter of an account into the one the engine gets: the encryption layer when the account is
/// encrypted, the guard against an encrypted server otherwise. There is no third kind: a backend cannot build an
/// engine from a raw adapter, so nothing reaches the server outside the layer.
public struct AdapterPreparation: Sendable {
    private let account: SyncAccount
    private let keyAccount: String
    private let keys: any VaultKeyStore
    /// What the engine gets for a vault whose first download has not finished (``DownloadOnlyAdapter``).
    private let download: Download?

    struct Download: Sendable {
        let exists: @Sendable (RemoteFileInfo) -> Bool
        let report: @Sendable (DownloadProgress) -> Void
    }

    init(account: SyncAccount, vault: UUID, keys: any VaultKeyStore, download: Download? = nil) {
        self.account = account
        self.download = download
        keyAccount = Self.keyAccount(vault)
        self.keys = keys
    }

    /// The account name of the key in a ``VaultKeyStore``: the vault of this device.
    static func keyAccount(_ vault: UUID) -> String { vault.uuidString.lowercased() }

    /// The adapter for the engine. An encrypted account opens the vault with the key of this device: no key is
    /// ``SyncEncryptionProblem/passwordRequired``, a key of another vault `keyDoesNotMatch`; nothing is written.
    public func prepare(_ raw: any SyncAdapter) async throws -> any SyncAdapter {
        let adapter = try await opened(raw)
        guard let download else { return adapter }
        return DownloadOnlyAdapter(adapter, exists: download.exists, report: download.report)
    }

    private func opened(_ raw: any SyncAdapter) async throws -> any SyncAdapter {
        guard account.isEncrypted else { return PlaintextGuardAdapter(raw) }
        let key: VaultKey?
        do { key = try await keys.loadKey(account: keyAccount) } catch {
            throw (error as? SyncSetupError) ?? .keychain((error as NSError).localizedDescription)
        }
        guard let key else { throw SyncSetupError.encryption(.passwordRequired) }
        return try await VaultEncryption.unlock(raw, key: key)
    }
}

#if canImport(Security)
/// The Keychain as the home of the vault key (`docs/adr/0007-sifrovani-vaultu.md`): one generic password per vault
/// in the data protection keychain, readable after the first unlock and on this device only (no iCloud Keychain
/// sync, no backup). The same pattern as ``KeychainSyncCredentialStore``; the key never goes to a file or a log.
public struct KeychainVaultKeyStore: VaultKeyStore {
    public let service: String
    /// The group of the app and the one shared with the Mac app; both `nil` on the Mac (``KeychainAccessGroups``).
    let ownGroup: String?
    let sharedGroup: String?
    let keychain: any KeychainCalls

    public init(service: String = "com.note62.sync.key") {
        self.init(
            service: service, ownGroup: KeychainAccessGroups.own, sharedGroup: KeychainAccessGroups.shared,
            keychain: SystemKeychain())
    }

    init(service: String, ownGroup: String?, sharedGroup: String?, keychain: any KeychainCalls) {
        self.service = service
        self.ownGroup = ownGroup
        self.sharedGroup = sharedGroup
        self.keychain = keychain
    }

    private func query(_ account: String) -> [String: Any] {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecUseDataProtectionKeychain as String: true,
        ]
        // Never the items of the Mac app, whose group the iOS app can reach (ADR 0007).
        if let ownGroup { query[kSecAttrAccessGroup as String] = ownGroup }
        return query
    }

    public func loadKey(account: String) async throws -> VaultKey? {
        var search = query(account)
        search[kSecReturnData as String] = true
        search[kSecMatchLimit as String] = kSecMatchLimitOne
        let (status, data) = keychain.copy(search)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data else { throw Self.error(status) }
        // A value that is not a key is no key: the password is asked for again and the item replaced.
        return try? VaultKey(rawBytes: data)
    }

    public func saveKey(_ key: VaultKey, account: String) async throws {
        let accessible = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        var item = query(account)
        item[kSecValueData as String] = key.exportedBytes()
        item[kSecAttrAccessible as String] = accessible
        var status = keychain.add(item)
        // Update in place: deleting first would lose the working key when the Keychain then refuses the new one.
        if status == errSecDuplicateItem {
            let changes: [String: Any] = [
                kSecValueData as String: key.exportedBytes(), kSecAttrAccessible as String: accessible,
            ]
            status = keychain.update(query(account), changes)
        }
        guard status == errSecSuccess else { throw Self.error(status) }
    }

    public func removeKey(account: String) async throws {
        let status = keychain.delete(query(account))
        guard status == errSecSuccess || status == errSecItemNotFound else { throw Self.error(status) }
    }

    private static func error(_ status: OSStatus) -> SyncSetupError {
        .keychain((SecCopyErrorMessageString(status, nil) as String?) ?? "OSStatus \(status)")
    }
}
#endif
