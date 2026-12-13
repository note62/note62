import Foundation
import SyncKit

@testable import SharedUI

/// iCloud Keychain in memory: the synchronized items every device of the account sees, with switches that make the
/// Keychain refuse.
actor FakeICloudKeychain {
    private var items: [String: Data] = [:]
    private var refusesWrites = false
    private var refusesRemoval = false
    private var refusesReads = false

    func refuseWrites(_ value: Bool) { refusesWrites = value }
    func refuseRemoval(_ value: Bool) { refusesRemoval = value }
    func refuseReads(_ value: Bool) { refusesReads = value }

    var vaultIDs: [String] { Array(items.keys) }

    func rawKey(_ vaultID: String) -> Data? { items[vaultID] }

    func put(_ key: VaultKey, vaultID: String) { items[vaultID] = key.exportedBytes() }

    fileprivate func load(_ vaultID: String) throws -> VaultKey? {
        if refusesReads { throw SyncSetupError.keychain("read refused") }
        return try items[vaultID].map { try VaultKey(rawBytes: $0) }
    }

    fileprivate func save(_ key: VaultKey, _ vaultID: String) throws {
        if refusesWrites { throw SyncSetupError.keychain("write refused") }
        items[vaultID] = key.exportedBytes()
    }

    fileprivate func remove(_ vaultID: String) throws {
        if refusesRemoval { throw SyncSetupError.keychain("removal refused") }
        items[vaultID] = nil
    }
}

/// The key store of one device: its own items and the iCloud Keychain it shares with the other devices.
struct SharingKeyStore: SharedVaultKeyStore {
    let device = InMemoryVaultKeyStore()
    let iCloud: FakeICloudKeychain

    func loadKey(account: String) async throws -> VaultKey? { try await device.loadKey(account: account) }
    func saveKey(_ key: VaultKey, account: String) async throws { await device.saveKey(key, account: account) }
    func removeKey(account: String) async throws { await device.removeKey(account: account) }
    func loadSharedKey(vaultID: String) async throws -> VaultKey? { try await iCloud.load(vaultID) }
    func saveSharedKey(_ key: VaultKey, vaultID: String) async throws { try await iCloud.save(key, vaultID) }
    func removeSharedKey(vaultID: String) async throws { try await iCloud.remove(vaultID) }
}
