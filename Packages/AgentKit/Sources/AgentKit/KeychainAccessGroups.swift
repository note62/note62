import Foundation

#if canImport(Security)
import Security
#endif

/// The Keychain access groups of the app (ADR 0007). The iOS app has two: its own, and the one of the Mac app, which
/// only the shared vault key uses. A query without a group searches, changes and deletes in all of them, so every other
/// item is pinned to the own group. The names come from the `Info.plist` of the app (the team prefix is filled in by
/// signing); the Mac app has no such keys, so its queries stay as they were.
public enum KeychainAccessGroups {
    /// The group of the app, `nil` when the app does not declare one or this build may not use it.
    public static let own = available(infoValue("Note62KeychainGroup"))

    /// The group the shared vault key lives in, common with the Mac app.
    public static let shared = own == nil ? nil : available(infoValue("Note62SharedKeychainGroup"))

    /// `group` when it can be used: `nil` for a value with no team prefix (an unsigned build) and when the Keychain says
    /// the app is not entitled to it (a wrongly signed build).
    static func available(_ group: String?, probe: (String) -> Int32 = probe) -> String? {
        guard let group, !group.isEmpty, !group.hasPrefix("com.") else { return nil }
        // errSecMissingEntitlement
        return probe(group) == -34018 ? nil : group
    }

    private static func infoValue(_ key: String) -> String? {
        Bundle.main.object(forInfoDictionaryKey: key) as? String
    }

    private static func probe(_ group: String) -> Int32 {
        #if canImport(Security)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "com.note62.group-probe",
            kSecAttrAccessGroup as String: group,
            kSecUseDataProtectionKeychain as String: true,
        ]
        return SecItemCopyMatching(query as CFDictionary, nil)
        #else
        return 0
        #endif
    }
}
