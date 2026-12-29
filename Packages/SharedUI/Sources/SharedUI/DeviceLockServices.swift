import AgentKit
import Foundation
import IconKit
import LockKit

#if canImport(LocalAuthentication) && canImport(Security)
import LocalAuthentication
import Security

/// The Keychain as the device cache of the unlocked private key (docs/16): the item is readable only when the
/// device is unlocked, never leaves this device and is protected by `SecAccessControl` with the current set of
/// biometrics (`.biometryCurrentSet`): a new fingerprint or face invalidates it and the password is needed once.
///
/// On the Mac, creating such an item needs a signed build with a keychain access group; an unsigned (ad hoc) build
/// fails with `errSecMissingEntitlement`. The error is thrown and the lock model then offers the password only.
public struct KeychainLockKeyStore: LockDeviceKeyStore {
    public struct Failure: Error, Equatable {
        public let status: OSStatus
    }

    public static let service = "com.note62.lock-key"

    public init() {}

    private static func query(kid: String) -> [String: Any] {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.service,
            kSecAttrAccount as String: kid,
            kSecUseDataProtectionKeychain as String: true,
        ]
        // Never the items of the Mac app, whose group the iOS app can reach (ADR 0007).
        if let group = KeychainAccessGroups.own { query[kSecAttrAccessGroup as String] = group }
        return query
    }

    public func store(rawPrivateKey: Data, kid: String) async throws {
        try await Self.background {
            let query = Self.query(kid: kid)
            var error: Unmanaged<CFError>?
            guard
                let access = SecAccessControlCreateWithFlags(
                    nil, kSecAttrAccessibleWhenUnlockedThisDeviceOnly, .biometryCurrentSet, &error)
            else { throw Failure(status: errSecParam) }
            SecItemDelete(query as CFDictionary)
            var item = query
            item[kSecAttrAccessControl as String] = access
            item[kSecValueData as String] = rawPrivateKey
            let status = SecItemAdd(item as CFDictionary, nil)
            guard status == errSecSuccess else { throw Failure(status: status) }
        }
    }

    public func load(kid: String) async throws -> Data? {
        try await Self.background {
            let query = Self.query(kid: kid)
            let context = LAContext()
            context.localizedReason = String(localized: "Unlock your locked notes")
            var request = query
            request[kSecReturnData as String] = true
            request[kSecMatchLimit as String] = kSecMatchLimitOne
            request[kSecUseAuthenticationContext as String] = context
            var result: CFTypeRef?
            let status = SecItemCopyMatching(request as CFDictionary, &result)
            if status == errSecItemNotFound { return nil }
            if status == errSecUserCanceled { throw LockDeviceKeyCancelled() }
            guard status == errSecSuccess, let data = result as? Data else { throw Failure(status: status) }
            return data
        }
    }

    public func holds(kid: String) async -> Bool {
        let status = try? await Self.background {
            let context = LAContext()
            context.interactionNotAllowed = true
            var request = Self.query(kid: kid)
            request[kSecReturnAttributes as String] = true
            request[kSecUseAuthenticationContext as String] = context
            var result: CFTypeRef?
            return SecItemCopyMatching(request as CFDictionary, &result)
        }
        // It is there, but reading it needs the biometry.
        return status == errSecSuccess || status == errSecInteractionNotAllowed
    }

    public func remove(kid: String) async throws {
        try await Self.background {
            let query = Self.query(kid: kid)
            let status = SecItemDelete(query as CFDictionary)
            guard status == errSecSuccess || status == errSecItemNotFound else { throw Failure(status: status) }
        }
    }

    /// Keychain calls block (and `load` waits for the biometry): never on the main thread.
    private static func background<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(with: Result { try work() })
            }
        }
    }
}

/// Biometry availability. The biometric prompt itself comes from the Keychain item (its access control), so the
/// gate cannot be skipped by calling `authenticate` less.
public struct LocalBiometrics: LockBiometricAuthenticator {
    public init() {}

    public var isAvailable: Bool { Self.kind != .none }

    /// The biometry of this device (`.none` when there is none or it is not set up).
    public static var kind: BiometryKind {
        let context = LAContext()
        var error: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &error) else { return .none }
        switch context.biometryType {
        case .touchID: return .touchID
        case .faceID: return .faceID
        case .opticID: return .opticID
        default: return .none
        }
    }

    public func authenticate(reason: String) async throws {
        try await LAContext().evaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, localizedReason: reason)
    }
}

extension LockServices {
    /// Minutes of inactivity until the notes lock (`UserDefaults` key `lockIdleMinutes`, default 5, `0` never).
    public static let idleMinutesKey = "lockIdleMinutes"

    /// The services of the app: the Keychain, the biometry of the device and the idle time of the settings.
    public static var app: LockServices {
        #if DEBUG
        // Automation without the Keychain (`-N62NoKeychain YES`): the password is the only way, nothing is stored.
        if UserDefaults.standard.bool(forKey: "N62NoKeychain") {
            return LockServices(idleTimeout: idleTimeout)
        }
        #endif
        return LockServices(keyStore: KeychainLockKeyStore(), biometrics: LocalBiometrics(), idleTimeout: idleTimeout)
    }

    public static var idleTimeout: TimeInterval {
        let minutes = UserDefaults.standard.object(forKey: idleMinutesKey) as? Int ?? 5
        return TimeInterval(max(0, minutes) * 60)
    }
}
#endif

/// The biometry a device has: the apps name it in their buttons and notices.
public enum BiometryKind: Equatable, Sendable {
    case none
    case touchID
    case faceID
    case opticID

    /// The icon of the button.
    public var symbol: AppIcon {
        switch self {
        case .none, .touchID: .touchID
        case .faceID: .faceID
        case .opticID: .opticID
        }
    }

    /// The title of the button that unlocks with it.
    public var unlockTitle: String {
        switch self {
        case .none, .touchID: String(localized: "Unlock with Touch ID")
        case .faceID: String(localized: "Unlock with Face ID")
        case .opticID: String(localized: "Unlock with Optic ID")
        }
    }
}
