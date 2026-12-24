import Foundation

#if canImport(Security)
import Security
#endif

/// Where API keys live. The agent asks for the key for every request and never keeps it.
public protocol SecretStore: Sendable {
    func secret(for account: String) async throws -> String?
    func setSecret(_ value: String, for account: String) async throws
    func removeSecret(for account: String) async throws
}

/// A store in memory, for tests and previews.
public actor InMemorySecretStore: SecretStore {
    private var values: [String: String]

    public init(_ values: [String: String] = [:]) {
        self.values = values
    }

    public func secret(for account: String) -> String? { values[account] }
    public func setSecret(_ value: String, for account: String) { values[account] = value }
    public func removeSecret(for account: String) { values[account] = nil }
}

#if canImport(Security)
/// Keychain store (generic passwords). With `synchronizable` the keys travel through iCloud Keychain
/// (docs/08); without it they stay on this device. The app needs the Keychain entitlement (every signed
/// build has it), an unsigned command line process gets `AgentError.secretStore`.
public struct KeychainSecretStore: SecretStore {
    public let service: String
    public let synchronizable: Bool
    /// The access group the items are pinned to, `nil` for the default one (``KeychainAccessGroups``).
    public let accessGroup: String?

    public init(
        service: String = "com.note62.agent", synchronizable: Bool = false,
        accessGroup: String? = KeychainAccessGroups.own
    ) {
        self.accessGroup = accessGroup
        self.service = service
        self.synchronizable = synchronizable
    }

    private func query(_ account: String) -> [String: Any] {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecAttrSynchronizable as String: kSecAttrSynchronizableAny,
            kSecUseDataProtectionKeychain as String: true,
        ]
        if let accessGroup { query[kSecAttrAccessGroup as String] = accessGroup }
        return query
    }

    public func secret(for account: String) async throws -> String? {
        var search = query(account)
        search[kSecReturnData as String] = true
        search[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(search as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data else { throw Self.error(status) }
        return String(data: data, encoding: .utf8)
    }

    public func setSecret(_ value: String, for account: String) async throws {
        try await removeSecret(for: account)
        var item = query(account)
        item[kSecAttrSynchronizable as String] = synchronizable
        item[kSecValueData as String] = Data(value.utf8)
        item[kSecAttrAccessible as String] =
            synchronizable ? kSecAttrAccessibleAfterFirstUnlock : kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let status = SecItemAdd(item as CFDictionary, nil)
        guard status == errSecSuccess else { throw Self.error(status) }
    }

    public func removeSecret(for account: String) async throws {
        let status = SecItemDelete(query(account) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw Self.error(status) }
    }

    private static func error(_ status: OSStatus) -> AgentError {
        .secretStore((SecCopyErrorMessageString(status, nil) as String?) ?? "OSStatus \(status)")
    }
}
#endif
