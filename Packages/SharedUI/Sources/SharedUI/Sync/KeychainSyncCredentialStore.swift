import Foundation

#if canImport(Security)
import Security

/// The Keychain as the home of the synchronization secrets: one generic password per vault, the JSON of
/// ``SyncSecret``, readable on this device only. A signed build is needed (an unsigned one gets
/// ``SyncSetupError/keychain(_:)``); the secret never goes to a file or a log.
public struct KeychainSyncCredentialStore: SyncCredentialStore {
    public let service: String

    public init(service: String = "com.note62.sync") {
        self.service = service
    }

    private func query(_ vault: UUID) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: vault.uuidString.lowercased(),
            kSecUseDataProtectionKeychain as String: true,
        ]
    }

    public func secret(for vault: UUID) async throws -> SyncSecret? {
        var search = query(vault)
        search[kSecReturnData as String] = true
        search[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(search as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data else { throw Self.error(status) }
        return try? JSONDecoder().decode(SyncSecret.self, from: data)
    }

    public func setSecret(_ secret: SyncSecret, for vault: UUID) async throws {
        let data = try JSONEncoder().encode(secret)
        let accessible = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        var item = query(vault)
        item[kSecValueData as String] = data
        item[kSecAttrAccessible as String] = accessible
        var status = SecItemAdd(item as CFDictionary, nil)
        // Update in place: deleting first would lose the working secret when the Keychain then refuses the new one.
        if status == errSecDuplicateItem {
            let changes: [String: Any] = [kSecValueData as String: data, kSecAttrAccessible as String: accessible]
            status = SecItemUpdate(query(vault) as CFDictionary, changes as CFDictionary)
        }
        guard status == errSecSuccess else { throw Self.error(status) }
    }

    public func removeSecret(for vault: UUID) async throws {
        let status = SecItemDelete(query(vault) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw Self.error(status) }
    }

    private static func error(_ status: OSStatus) -> SyncSetupError {
        .keychain((SecCopyErrorMessageString(status, nil) as String?) ?? "OSStatus \(status)")
    }
}
#endif
