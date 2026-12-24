import Foundation
import SyncKit

#if canImport(Security)
import Security
#endif

/// Optional second home of the vault key: a copy that the system keeps in sync between the devices of one Apple
/// Account (iCloud Keychain). It is addressed by the ID in the public header of the encrypted vault, not by the local
/// ID of the vault folder, because that is what every device of the vault knows. The per-device copy of
/// ``VaultKeyStore`` stays the one a device works with; this one only hands the key to a device that has none
/// (`docs/adr/0007-sifrovani-vaultu.md`, "Sdílení klíče přes iCloud Keychain"). The key is never logged or written to
/// a file.
public protocol SharedVaultKeyStore: VaultKeyStore {
    func loadSharedKey(vaultID: String) async throws -> VaultKey?
    func saveSharedKey(_ key: VaultKey, vaultID: String) async throws
    func removeSharedKey(vaultID: String) async throws
}

/// Where the sharing of the key stands, for the switch in the settings.
public enum KeySharingState: Equatable, Sendable {
    /// The account is not encrypted or the key store cannot share keys: no switch.
    case unavailable
    /// Not read yet, or the server (which holds the ID of the vault) could not be asked.
    case unknown
    case off
    case on
    /// A change to on (`true`) or off is running.
    case changing(to: Bool)
}

#if canImport(Security)
/// The synchronizable item of the Keychain: its own service name next to the per-device item, data protection
/// keychain, `kSecAttrSynchronizable`, readable after the first unlock (a synchronized item cannot be
/// `ThisDeviceOnly`). A signed build with a keychain access group is needed, like for the per-device item. On iOS the
/// item lives in the access group of the Mac app, so that both apps see it (``KeychainAccessGroups``).
extension KeychainVaultKeyStore: SharedVaultKeyStore {
    private var sharedService: String { service + ".shared" }

    /// Without a `group` the query reaches every access group of the app.
    private func sharedQuery(_ vaultID: String, group: String? = nil) -> [String: Any] {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: sharedService,
            kSecAttrAccount as String: vaultID,
            kSecAttrSynchronizable as String: true,
            kSecUseDataProtectionKeychain as String: true,
        ]
        if let group { query[kSecAttrAccessGroup as String] = group }
        return query
    }

    /// Looks in all groups of the app. A copy that an earlier build of the iOS app left in its own group is moved to
    /// the group of the Mac app, where the Mac finds it.
    public func loadSharedKey(vaultID: String) async throws -> VaultKey? {
        if let sharedGroup {
            let (status, data) = copyShared(vaultID, group: sharedGroup)
            if status == errSecSuccess, let data {
                // A value that is not a key is no key: the password is asked for.
                guard let key = try? VaultKey(rawBytes: data) else { return nil }
                removeLeftover(vaultID)
                return key
            }
            guard status == errSecItemNotFound || status == errSecMissingEntitlement else {
                throw Self.sharedError(status)
            }
        }
        let (status, data) = copyShared(vaultID, group: nil)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data else { throw Self.sharedError(status) }
        guard let key = try? VaultKey(rawBytes: data) else { return nil }
        // A move that fails changes nothing: the key stays where it was found.
        if let sharedGroup, putShared(key, vaultID, group: sharedGroup) == errSecSuccess { removeLeftover(vaultID) }
        return key
    }

    /// On iOS the key goes to the group of the Mac app. A build that may not use it keeps to its own group.
    public func saveSharedKey(_ key: VaultKey, vaultID: String) async throws {
        if let sharedGroup {
            let status = putShared(key, vaultID, group: sharedGroup)
            if status == errSecSuccess {
                removeLeftover(vaultID)
                return
            }
            guard status == errSecMissingEntitlement else { throw Self.sharedError(status) }
        }
        let status = putShared(key, vaultID, group: ownGroup)
        guard status == errSecSuccess else { throw Self.sharedError(status) }
    }

    /// Deletes the item here and, through iCloud Keychain, on the other devices. Deliberately without a group: every
    /// copy of the shared key goes, the one of the Mac app too.
    public func removeSharedKey(vaultID: String) async throws {
        let status = keychain.delete(sharedQuery(vaultID))
        guard status == errSecSuccess || status == errSecItemNotFound else { throw Self.sharedError(status) }
    }

    private func copyShared(_ vaultID: String, group: String?) -> (status: OSStatus, data: Data?) {
        var search = sharedQuery(vaultID, group: group)
        search[kSecReturnData as String] = true
        search[kSecMatchLimit as String] = kSecMatchLimitOne
        return keychain.copy(search)
    }

    /// Adds the item or updates the one in the same group.
    private func putShared(_ key: VaultKey, _ vaultID: String, group: String?) -> OSStatus {
        let accessible = kSecAttrAccessibleAfterFirstUnlock
        var item = sharedQuery(vaultID, group: group)
        item[kSecValueData as String] = key.exportedBytes()
        item[kSecAttrAccessible as String] = accessible
        let status = keychain.add(item)
        guard status == errSecDuplicateItem else { return status }
        let changes: [String: Any] = [
            kSecValueData as String: key.exportedBytes(), kSecAttrAccessible as String: accessible,
        ]
        return keychain.update(sharedQuery(vaultID, group: group), changes)
    }

    /// The copy in the own group of the iOS app goes once the common group has the key.
    private func removeLeftover(_ vaultID: String) {
        guard let ownGroup, sharedGroup != nil else { return }
        _ = keychain.delete(sharedQuery(vaultID, group: ownGroup))
    }

    private static func sharedError(_ status: OSStatus) -> SyncSetupError {
        .keychain((SecCopyErrorMessageString(status, nil) as String?) ?? "OSStatus \(status)")
    }
}
#endif
