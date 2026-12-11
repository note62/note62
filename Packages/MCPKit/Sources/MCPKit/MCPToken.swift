import Foundation

#if canImport(Security)
import Security
#endif

/// The secret that opens the local MCP server (docs/08). Every request carries it as a bearer token.
public enum MCPToken {
    /// A new random token: 256 bits from the system generator, `n62_` and base64url without padding.
    public static func generate() -> String {
        var generator = SystemRandomNumberGenerator()
        let bytes = (0..<32).map { _ in UInt8.random(in: .min ... .max, using: &generator) }
        let encoded = Data(bytes).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        return "n62_" + encoded
    }

    /// Compares without stopping at the first different byte, so the time does not tell how much matched.
    public static func matches(_ given: String, _ expected: String) -> Bool {
        let a = Array(given.utf8)
        let b = Array(expected.utf8)
        var difference = UInt8(truncatingIfNeeded: a.count ^ b.count)
        for index in 0..<max(a.count, b.count) {
            difference |= (index < a.count ? a[index] : 0) ^ (index < b.count ? b[index] : 0)
        }
        return difference == 0
    }
}

/// Where the token lives between runs of the app.
public protocol MCPTokenStore: Sendable {
    func token() throws -> String?
    func setToken(_ token: String) throws
    func removeToken() throws
}

/// A store in memory, for tests and previews.
public final class InMemoryMCPTokenStore: MCPTokenStore, @unchecked Sendable {
    private let lock = NSLock()
    private var value: String?

    public init(_ value: String? = nil) {
        self.value = value
    }

    public func token() -> String? { lock.withLock { value } }
    public func setToken(_ token: String) { lock.withLock { value = token } }
    public func removeToken() { lock.withLock { value = nil } }
}

public struct MCPTokenStoreError: Error, Sendable, Equatable {
    public var message: String

    public init(message: String) {
        self.message = message
    }
}

#if canImport(Security)
/// The token as a generic password of the Keychain of this device (never synchronized: the server is local).
public struct KeychainMCPTokenStore: MCPTokenStore {
    public let service: String
    public let account: String

    public init(service: String = "com.note62.mcp", account: String = "server-token") {
        self.service = service
        self.account = account
    }

    private var query: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecUseDataProtectionKeychain as String: true,
        ]
    }

    public func token() throws -> String? {
        var search = query
        search[kSecReturnData as String] = true
        search[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(search as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data else { throw Self.error(status) }
        return String(data: data, encoding: .utf8)
    }

    public func setToken(_ token: String) throws {
        try removeToken()
        var item = query
        item[kSecValueData as String] = Data(token.utf8)
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let status = SecItemAdd(item as CFDictionary, nil)
        guard status == errSecSuccess else { throw Self.error(status) }
    }

    public func removeToken() throws {
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw Self.error(status) }
    }

    private static func error(_ status: OSStatus) -> MCPTokenStoreError {
        MCPTokenStoreError(message: (SecCopyErrorMessageString(status, nil) as String?) ?? "OSStatus \(status)")
    }
}
#endif
