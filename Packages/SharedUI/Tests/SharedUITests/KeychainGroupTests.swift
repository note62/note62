#if canImport(Security)
import Foundation
import Security
import SyncKit
import Testing

@testable import SharedUI

/// The items of a Keychain with access groups, shared by the apps that look into it.
private final class Items: @unchecked Sendable {
    struct Item {
        var service: String
        var account: String
        var synchronizable: Bool
        var group: String
        var data: Data
    }

    private let lock = NSLock()
    private var all: [Item] = []

    func access<T>(_ work: (inout [Item]) -> T) -> T { lock.withLock { work(&all) } }

    var groups: [String] { access { $0.map(\.group).sorted() } }
}

/// One app: the groups it is entitled to, the first one being the default. A query without a group reaches all of them.
private struct FakeKeychain: KeychainCalls {
    let items: Items
    let entitled: [String]

    private func matches(_ item: Items.Item, _ query: [String: Any]) -> Bool {
        let group = query[kSecAttrAccessGroup as String] as? String
        return item.service == query[kSecAttrService as String] as? String
            && item.account == query[kSecAttrAccount as String] as? String
            && item.synchronizable == (query[kSecAttrSynchronizable as String] as? Bool ?? false)
            && (group.map { $0 == item.group } ?? entitled.contains(item.group))
    }

    private func refuses(_ query: [String: Any]) -> Bool {
        (query[kSecAttrAccessGroup as String] as? String).map { !entitled.contains($0) } ?? false
    }

    func copy(_ query: [String: Any]) -> (status: OSStatus, data: Data?) {
        guard !refuses(query) else { return (errSecMissingEntitlement, nil) }
        let found = items.access { $0.first { matches($0, query) } }
        return found.map { (errSecSuccess, $0.data) } ?? (errSecItemNotFound, nil)
    }

    func add(_ item: [String: Any]) -> OSStatus {
        guard !refuses(item) else { return errSecMissingEntitlement }
        let added = Items.Item(
            service: item[kSecAttrService as String] as? String ?? "",
            account: item[kSecAttrAccount as String] as? String ?? "",
            synchronizable: item[kSecAttrSynchronizable as String] as? Bool ?? false,
            group: item[kSecAttrAccessGroup as String] as? String ?? entitled[0],
            data: item[kSecValueData as String] as? Data ?? Data())
        return items.access { all in
            let exists = all.contains {
                $0.service == added.service && $0.account == added.account
                    && $0.synchronizable == added.synchronizable && $0.group == added.group
            }
            guard !exists else { return errSecDuplicateItem }
            all.append(added)
            return errSecSuccess
        }
    }

    func update(_ query: [String: Any], _ changes: [String: Any]) -> OSStatus {
        guard !refuses(query) else { return errSecMissingEntitlement }
        return items.access { all in
            var status = errSecItemNotFound
            for index in all.indices where matches(all[index], query) {
                all[index].data = changes[kSecValueData as String] as? Data ?? all[index].data
                status = errSecSuccess
            }
            return status
        }
    }

    func delete(_ query: [String: Any]) -> OSStatus {
        guard !refuses(query) else { return errSecMissingEntitlement }
        return items.access { all in
            let before = all.count
            all.removeAll { matches($0, query) }
            return all.count < before ? errSecSuccess : errSecItemNotFound
        }
    }
}

@Suite struct KeychainGroupTests {
    private let items = Items()
    private let vaultID = "vault-header-id"
    private let key: VaultKey

    init() throws { key = try VaultKey.generate() }

    private var phone: KeychainVaultKeyStore { store(entitled: ["T.own", "T.mac"], own: "T.own", shared: "T.mac") }
    /// An iOS build from before the common group.
    private var oldPhone: KeychainVaultKeyStore { store(entitled: ["T.own"], own: nil, shared: nil) }
    private var mac: KeychainVaultKeyStore { store(entitled: ["T.mac"], own: nil, shared: nil) }

    private func store(entitled: [String], own: String?, shared: String?) -> KeychainVaultKeyStore {
        KeychainVaultKeyStore(
            service: "test.key", ownGroup: own, sharedGroup: shared,
            keychain: FakeKeychain(items: items, entitled: entitled))
    }

    @Test func aKeyOfTheMacIsFoundByThePhone() async throws {
        try await mac.saveSharedKey(key, vaultID: vaultID)
        let found = try await phone.loadSharedKey(vaultID: vaultID)
        #expect(found?.exportedBytes() == key.exportedBytes())
    }

    @Test func aKeyOfThePhoneIsWrittenWhereTheMacReadsIt() async throws {
        try await phone.saveSharedKey(key, vaultID: vaultID)
        try await phone.saveSharedKey(key, vaultID: vaultID)
        #expect(items.groups == ["T.mac"])
        let found = try await mac.loadSharedKey(vaultID: vaultID)
        #expect(found?.exportedBytes() == key.exportedBytes())
    }

    @Test func anOldItemIsMovedToTheCommonGroup() async throws {
        try await oldPhone.saveSharedKey(key, vaultID: vaultID)
        #expect(items.groups == ["T.own"])
        let found = try await phone.loadSharedKey(vaultID: vaultID)
        #expect(found?.exportedBytes() == key.exportedBytes())
        #expect(items.groups == ["T.mac"])
    }

    @Test func aLeftoverNextToTheCommonItemGoes() async throws {
        try await oldPhone.saveSharedKey(key, vaultID: vaultID)
        try await mac.saveSharedKey(key, vaultID: vaultID)
        _ = try await phone.loadSharedKey(vaultID: vaultID)
        #expect(items.groups == ["T.mac"])
    }

    @Test func turningTheSharingOffRemovesEveryCopy() async throws {
        try await oldPhone.saveSharedKey(key, vaultID: vaultID)
        try await mac.saveSharedKey(key, vaultID: vaultID)
        try await phone.removeSharedKey(vaultID: vaultID)
        #expect(items.groups.isEmpty)
    }

    @Test func theKeyOfTheDeviceStaysInTheOwnGroup() async throws {
        // The same item in the group of the Mac app (the iOS app on a Mac can reach it).
        try await mac.saveKey(key, account: "device")
        let none = try await phone.loadKey(account: "device")
        #expect(none == nil)
        let other = try VaultKey.generate()
        try await phone.saveKey(other, account: "device")
        try await phone.saveKey(other, account: "device")
        try await phone.removeKey(account: "device")
        let kept = try await mac.loadKey(account: "device")
        #expect(kept?.exportedBytes() == key.exportedBytes())
    }

    @Test func aGroupTheBuildMayNotUseIsNoError() async throws {
        let unsigned = store(entitled: ["T.own"], own: "T.own", shared: "T.mac")
        let none = try await unsigned.loadSharedKey(vaultID: vaultID)
        #expect(none == nil)
        try await unsigned.saveSharedKey(key, vaultID: vaultID)
        #expect(items.groups == ["T.own"])
        let found = try await unsigned.loadSharedKey(vaultID: vaultID)
        #expect(found?.exportedBytes() == key.exportedBytes())
        #expect(items.groups == ["T.own"])
        try await unsigned.removeSharedKey(vaultID: vaultID)
        #expect(items.groups.isEmpty)
    }
}
#endif
