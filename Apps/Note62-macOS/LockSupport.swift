import Foundation
import LocalAuthentication
import LockKit
import Security
import SharedUI

/// The Keychain as the device cache of the unlocked private key (docs/16): the item is readable only when the
/// device is unlocked, never leaves this device and is protected by `SecAccessControl` with the current set of
/// fingerprints (`.biometryCurrentSet`): a new fingerprint invalidates it and the password is needed once.
///
/// Creating such an item needs a signed build with a keychain access group; an unsigned (ad hoc) build fails with
/// `errSecMissingEntitlement`. The error is thrown and the lock model then offers the password only.
struct KeychainLockKeyStore: LockDeviceKeyStore {
    struct Failure: Error, Equatable {
        let status: OSStatus
    }

    static let service = "com.note62.lock-key"

    private static func query(kid: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.service,
            kSecAttrAccount as String: kid,
            kSecUseDataProtectionKeychain as String: true,
        ]
    }

    func store(rawPrivateKey: Data, kid: String) async throws {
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

    func load(kid: String) async throws -> Data? {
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
            guard status == errSecSuccess, let data = result as? Data else { throw Failure(status: status) }
            return data
        }
    }

    func remove(kid: String) async throws {
        try await Self.background {
            let query = Self.query(kid: kid)
            let status = SecItemDelete(query as CFDictionary)
            guard status == errSecSuccess || status == errSecItemNotFound else { throw Failure(status: status) }
        }
    }

    /// Keychain calls block (and `load` waits for the fingerprint): never on the main thread.
    private static func background<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(with: Result { try work() })
            }
        }
    }
}

/// Touch ID availability. The biometric prompt itself comes from the Keychain item (its access control), so the
/// gate cannot be skipped by calling `authenticate` less.
struct LocalBiometrics: LockBiometricAuthenticator {
    var isAvailable: Bool {
        var error: NSError?
        return LAContext().canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &error)
    }

    func authenticate(reason: String) async throws {
        try await LAContext().evaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, localizedReason: reason)
    }
}

extension LockServices {
    /// Minutes of inactivity until the notes lock (`UserDefaults` key `lockIdleMinutes`, default 5, `0` never).
    static let idleMinutesKey = "lockIdleMinutes"

    static var app: LockServices {
        #if DEBUG
        // Automation without the Keychain (`-N62NoKeychain YES`): the password is the only way, nothing is stored.
        if UserDefaults.standard.bool(forKey: "N62NoKeychain") {
            return LockServices(idleTimeout: idleTimeout)
        }
        #endif
        return LockServices(keyStore: KeychainLockKeyStore(), biometrics: LocalBiometrics(), idleTimeout: idleTimeout)
    }

    static var idleTimeout: TimeInterval {
        let minutes = UserDefaults.standard.object(forKey: idleMinutesKey) as? Int ?? 5
        return TimeInterval(max(0, minutes) * 60)
    }
}
