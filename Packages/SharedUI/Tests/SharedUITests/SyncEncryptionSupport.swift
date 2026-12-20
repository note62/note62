import Foundation
import LockKit
import SyncKit
import VaultKit

@testable import SharedUI

/// A cheap derivation of the key from the password, so that the tests wait for milliseconds. The bounds accept it.
let fastEncryption = VaultEncryptionConfiguration(
    timeCost: 2, memoryKiB: 64, parallelism: 1,
    policy: VaultEncryptionPolicy(
        minimumTimeCost: 1, maximumTimeCost: 6, minimumMemoryKiB: 8, maximumMemoryKiB: 262_144, maximumParallelism: 4))

/// Obviously invented secrets of the tests.
let testVaultPassword = "tango-violet-quartz-meadow"
let otherVaultPassword = "lantern-orbit-plume-saddle"

/// One Mac: its own vault, its own stores and keys, a backend that talks to the one shared server in memory.
@MainActor
struct EncryptionClient {
    let folder: TempFolder
    let support: TempFolder
    let vault: Vault
    let stores = InMemorySyncStores()
    let keys: any VaultKeyStore
    let backend: MemorySyncBackend
    let service: SyncService
    let model: SyncSettingsModel

    init(
        server: InMemoryRemoteServer, files: [String: String] = [:], keys: any VaultKeyStore = InMemoryVaultKeyStore(),
        maximumFileSize: Int64? = nil, firstSync: FirstSyncMode = .merge
    ) throws {
        self.keys = keys
        folder = try TempFolder()
        support = try TempFolder()
        for (path, text) in files { try folder.write(path, text) }
        vault = try Vault.open(at: folder.url)
        var memory = MemorySyncBackend(server: server, deviceName: "Mac \(UUID().uuidString.prefix(4))")
        if let maximumFileSize { memory.maximumFileSize = maximumFileSize }
        backend = memory
        service = SyncService(
            vault: vault,
            services: SyncServices(
                accounts: FileSyncAccountStore(applicationSupport: support.url), credentials: stores,
                backend: backend, keys: keys, encryption: fastEncryption, schedule: fastSchedule,
                firstSync: firstSync))
        model = SyncSettingsModel(service: service)
    }

    /// Opens the form and types the connection into it (the load comes first: it fills the form from the account).
    func begin() async {
        await model.load()
        fillConnection()
    }

    private func fillConnection() {
        model.webDAVURL = "https://example.test/dav/"
        model.user = "tester"
        model.password = "correct-horse-battery"
    }

    /// Types a new password the way the form does, ready to turn the synchronization on with encryption.
    func typeNewPassword(_ password: String = testVaultPassword, understands: Bool = true) {
        model.encryptServer = true
        model.encryptionPassword = password
        model.encryptionPasswordRepeat = password
        model.understandsPasswordLoss = understands
    }

    /// The vault key of this device, `nil` when there is none.
    func storedKey() async throws -> VaultKey? {
        try await keys.loadKey(account: vault.id.uuidString.lowercased())
    }

    /// Whether this device holds a vault key.
    func keyIsStored() async -> Bool {
        let key = try? await storedKey()
        return key != nil
    }

    /// The text of a file of the vault, `nil` when there is none.
    func text(_ path: String) -> String? {
        try? String(contentsOf: folder.url.appendingPathComponent(path), encoding: .utf8)
    }

    /// A service and a form like the ones a new start of the app makes: the same account file, secrets and keys.
    func restarted() -> (service: SyncService, model: SyncSettingsModel) {
        let service = SyncService(
            vault: vault,
            services: SyncServices(
                accounts: FileSyncAccountStore(applicationSupport: support.url), credentials: stores,
                backend: backend, keys: keys, encryption: fastEncryption, schedule: fastSchedule))
        return (service, SyncSettingsModel(service: service))
    }

    /// Sets the vault up as encrypted on an empty server and returns the recovery key shown.
    func setUpEncryption(password: String = testVaultPassword) async throws -> RecoveryKey {
        await begin()
        typeNewPassword(password)
        await model.setEnabled(true)
        guard case .recoveryKey(let recovery) = model.encryptionStep else { throw EncryptionSetupFailure() }
        await model.confirmRecoveryKeySaved()
        return recovery
    }

    /// Joins the encrypted server with the password.
    func join(password: String = testVaultPassword) async {
        await begin()
        await model.setEnabled(true)
        model.encryptionPassword = password
        await model.unlock()
    }
}

struct EncryptionSetupFailure: Error {}

/// Whether `data` holds the bytes of `text`.
func contains(_ data: Data, _ text: String) -> Bool {
    data.range(of: Data(text.utf8)) != nil
}

/// A key store whose Keychain refuses to write for a while (an unsigned build, a locked keychain).
actor RefusingKeyStore: VaultKeyStore {
    private let inner = InMemoryVaultKeyStore()
    private var refuses = true

    func allowWrites() { refuses = false }

    func loadKey(account: String) async throws -> VaultKey? { try await inner.loadKey(account: account) }

    func saveKey(_ key: VaultKey, account: String) async throws {
        if refuses { throw SyncSetupError.keychain("refused") }
        await inner.saveKey(key, account: account)
    }

    func removeKey(account: String) async { await inner.removeKey(account: account) }
}
