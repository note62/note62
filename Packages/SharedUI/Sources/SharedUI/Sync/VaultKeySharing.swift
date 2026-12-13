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
/// `ThisDeviceOnly`). A signed build with a keychain access group is needed, like for the per-device item.
extension KeychainVaultKeyStore: SharedVaultKeyStore {
    private var sharedService: String { service + ".shared" }

    private func sharedQuery(_ vaultID: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: sharedService,
            kSecAttrAccount as String: vaultID,
            kSecAttrSynchronizable as String: true,
            kSecUseDataProtectionKeychain as String: true,
        ]
    }

    public func loadSharedKey(vaultID: String) async throws -> VaultKey? {
        var search = sharedQuery(vaultID)
        search[kSecReturnData as String] = true
        search[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(search as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data else { throw Self.sharedError(status) }
        // A value that is not a key is no key: the password is asked for.
        return try? VaultKey(rawBytes: data)
    }

    public func saveSharedKey(_ key: VaultKey, vaultID: String) async throws {
        let accessible = kSecAttrAccessibleAfterFirstUnlock
        var item = sharedQuery(vaultID)
        item[kSecValueData as String] = key.exportedBytes()
        item[kSecAttrAccessible as String] = accessible
        var status = SecItemAdd(item as CFDictionary, nil)
        if status == errSecDuplicateItem {
            let changes: [String: Any] = [
                kSecValueData as String: key.exportedBytes(), kSecAttrAccessible as String: accessible,
            ]
            status = SecItemUpdate(sharedQuery(vaultID) as CFDictionary, changes as CFDictionary)
        }
        guard status == errSecSuccess else { throw Self.sharedError(status) }
    }

    /// Deletes the item here and, through iCloud Keychain, on the other devices.
    public func removeSharedKey(vaultID: String) async throws {
        let status = SecItemDelete(sharedQuery(vaultID) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw Self.sharedError(status) }
    }

    private static func sharedError(_ status: OSStatus) -> SyncSetupError {
        .keychain((SecCopyErrorMessageString(status, nil) as String?) ?? "OSStatus \(status)")
    }
}
#endif
