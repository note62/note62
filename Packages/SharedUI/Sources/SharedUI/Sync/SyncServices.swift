import Foundation
import SyncKit
import VaultKit

/// What the app lends to the synchronization of every vault: where the accounts and the secrets live, what builds
/// the engine and when it runs. Tests and debug runs use the in-memory kinds.
public struct SyncServices: Sendable {
    public var accounts: any SyncAccountStore
    public var credentials: any SyncCredentialStore
    public var backend: any SyncBackend
    /// Where the keys of encrypted vaults live: the Keychain in the app, memory in tests (which then lose them).
    public var keys: any VaultKeyStore
    public var encryption: VaultEncryptionConfiguration
    public var schedule: SyncSchedule
    /// What the first run of a vault does when this device and the server both hold notes (`FirstSyncMode`): the apps
    /// show the question and use `ask` (``live``, `SyncService.firstSyncQuestion`), the default merges.
    public var firstSync: FirstSyncMode

    public init(
        accounts: any SyncAccountStore, credentials: any SyncCredentialStore, backend: any SyncBackend,
        keys: any VaultKeyStore, encryption: VaultEncryptionConfiguration = .standard,
        schedule: SyncSchedule = SyncSchedule(), firstSync: FirstSyncMode = .merge
    ) {
        self.accounts = accounts
        self.credentials = credentials
        self.backend = backend
        self.keys = keys
        self.encryption = encryption
        self.schedule = schedule
        self.firstSync = firstSync
    }

    #if canImport(Security)
    /// The app: accounts in `Application Support`, secrets in the Keychain, WebDAV and S3 over the network. Both
    /// apps show the question of the first run, so a run that finds notes on both sides stops and asks.
    public static func live(
        applicationSupport: URL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0],
        credentials: any SyncCredentialStore = KeychainSyncCredentialStore(),
        keys: any VaultKeyStore = KeychainVaultKeyStore(),
        encryption: VaultEncryptionConfiguration = .standard
    ) -> SyncServices {
        SyncServices(
            accounts: FileSyncAccountStore(applicationSupport: applicationSupport), credentials: credentials,
            backend: LiveSyncBackend(
                credentials: credentials, applicationSupport: applicationSupport, deviceName: deviceName()),
            keys: keys, encryption: encryption, firstSync: .ask)
    }
    #endif

    /// The name of this device in the names of conflict copies and in the history.
    public static func deviceName() -> String {
        #if os(macOS)
        if let name = Host.current().localizedName, !name.isEmpty { return name }
        #endif
        let host = ProcessInfo.processInfo.hostName
        return host.split(separator: ".").first.map(String.init) ?? "Note62"
    }
}

extension Duration {
    var seconds: TimeInterval {
        let parts = components
        return TimeInterval(parts.seconds) + TimeInterval(parts.attoseconds) / 1e18
    }
}
