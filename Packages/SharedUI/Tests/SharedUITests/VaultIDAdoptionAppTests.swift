import AgentKit
import Foundation
import SyncKit
import Testing
import VaultKit

@testable import SharedUI

/// Secrets that cannot be written: the Keychain refuses (a locked device, a missing entitlement).
private final class RefusingCredentials: SyncCredentialStore, @unchecked Sendable {
    let inner: InMemorySyncStores
    init(_ inner: InMemorySyncStores) { self.inner = inner }
    func secret(for vault: UUID) async throws -> SyncSecret? { try await inner.secret(for: vault) }
    func setSecret(_ secret: SyncSecret, for vault: UUID) async throws { throw CocoaError(.fileWriteNoPermission) }
    func removeSecret(for vault: UUID) async throws { try await inner.removeSecret(for: vault) }
    func headerValues(for vault: UUID) async throws -> [String: String] { try await inner.headerValues(for: vault) }
    func setHeaderValues(_ values: [String: String], for vault: UUID) async throws {
        try await inner.setHeaderValues(values, for: vault)
    }
}

/// The app adopts the shared vault ID of its server (#1008): the vault is closed, gets the server's ID with its
/// settings, secrets, account, sync state and history, and opens again. Synthetic data only: temporary folders,
/// a server in memory, `TestDefaults` and in-memory secrets.
@MainActor
@Suite struct VaultIDAdoptionAppTests {
    /// A device whose vault has its own ID and a server that has another one already.
    @MainActor struct Device {
        let folder: TempFolder
        let support: TempFolder
        let local: UUID
        let server: UUID
        let store = InMemoryVaultStore()
        let secrets = InMemorySyncStores()
        let keys = InMemoryVaultKeyStore()
        let defaults = TestDefaults()
        let bookmarks = FakeBookmarks()
        /// The Keychain of the agents' tokens (in memory).
        let agentSecrets = InMemorySecretStore()
        var backend = MemorySyncBackend()

        init() async throws {
            folder = try TempFolder()
            support = try TempFolder()
            try folder.write("Local.md", "# Local\n")
            local = try Vault.open(at: folder.url).id
            server = UUID()
            backend.sharesVaultID = true
            await backend.server.put(SyncedMetadata.vaultIDFile, SharedVaultID.encode(server))
            _ = await backend.server.put("Remote.md", "# Remote\n")
            var account = SyncAccount(kind: .webDAV, isEnabled: true, webDAVURL: "https://example.test/dav/")
            account = try await backend.probe(account, secret: testSecret)
            account.isEnabled = true
            try FileSyncAccountStore(applicationSupport: support.url).save(account, vault: local)
            try await secrets.setSecret(testSecret, for: local)
            try await secrets.setHeaderValues(["X-Team": "notes"], for: local)
            let key = try VaultKey(rawBytes: Data(repeating: 7, count: 32))
            try await keys.saveKey(key, account: AdapterPreparation.keyAccount(local))
            // A remote agent in settings of the vault's own: its token is kept under the vault ID.
            var own = AgentSettings()
            own.remoteAgents = [RemoteACPAgentSetting(id: "remote-1", name: "Remote", address: "wss://agent.test/")]
            agentStore.saveOverride(own, for: local)
            try await agentSecrets.setSecret("remote-token", for: RemoteAgentTokens.account(local, agent: "remote-1"))
        }

        func model(credentials: (any SyncCredentialStore)? = nil) -> AppModel {
            AppModel(
                store: store, bookmarks: bookmarks.service, welcomeNote: { WelcomeNote(fileName: "w.md", text: "w") },
                watcherBackend: .polling(interval: 0.1),
                syncServices: SyncServices(
                    accounts: FileSyncAccountStore(applicationSupport: support.url),
                    credentials: credentials ?? secrets, backend: backend, keys: keys, schedule: fastSchedule),
                applicationSupport: support.url, defaults: defaults.defaults,
                agentTokens: RemoteAgentTokens(store: agentStore, secrets: agentSecrets))
        }

        var agentStore: UserDefaultsAgentSettingsStore { UserDefaultsAgentSettingsStore(defaults: defaults.defaults) }

        /// The token of the remote agent under the ID `vault`.
        func agentToken(_ vault: UUID) async throws -> String? {
            try await agentSecrets.secret(for: RemoteAgentTokens.account(vault, agent: "remote-1"))
        }

        func manifestID() throws -> UUID { try Vault.open(at: folder.url).id }
    }

    @Test func theOpenVaultAdoptsTheServersIDAndKeepsItsState() async throws {
        let device = try await Device()
        let (local, server) = (device.local, device.server)
        let defaults = device.defaults.defaults
        defaults.set(Data("tabs".utf8), forKey: "workspace.\(local.uuidString)")
        defaults.set(["Local.md"], forKey: "notes.recent.\(local.uuidString)")
        defaults.set(true, forKey: "cssSnippets.enabled.\(local.uuidString)")
        defaults.set("own", forKey: "agent.instructions.vault.\(local.uuidString.lowercased())")
        defaults.set([local.uuidString, "other"], forKey: "agentWizard.dismissed")
        let history = VaultSupportFolders.history(applicationSupport: device.support.url, vaultID: local)
        try FileManager.default.createDirectory(at: history, withIntermediateDirectories: true)
        try Data("v1".utf8).write(to: history.appendingPathComponent("marker"))

        let model = device.model()
        await model.open(folder: device.folder.url)
        #expect(await eventually { model.session?.vault.id == server && model.session?.sync?.lastRun != nil })

        #expect(try device.manifestID() == server)
        #expect(device.store.recents.map(\.id) == [server])
        #expect(model.recents.map(\.id) == [server])
        #expect(device.store.lastVaultID == server)
        // Settings of the vault.
        #expect(defaults.data(forKey: "workspace.\(server.uuidString)") == Data("tabs".utf8))
        #expect(defaults.stringArray(forKey: "notes.recent.\(server.uuidString)") == ["Local.md"])
        #expect(defaults.bool(forKey: "cssSnippets.enabled.\(server.uuidString)"))
        #expect(defaults.string(forKey: "agent.instructions.vault.\(server.uuidString.lowercased())") == "own")
        #expect(defaults.stringArray(forKey: "agentWizard.dismissed") == [server.uuidString, "other"])
        #expect(defaults.dictionaryRepresentation().keys.allSatisfy { !$0.contains(local.uuidString) })
        // Secrets: under the new ID only.
        #expect(try await device.secrets.secret(for: server) == testSecret)
        #expect(try await device.secrets.secret(for: local) == nil)
        #expect(try await device.secrets.headerValues(for: server) == ["X-Team": "notes"])
        #expect(try await device.keys.loadKey(account: AdapterPreparation.keyAccount(server)) != nil)
        #expect(try await device.keys.loadKey(account: AdapterPreparation.keyAccount(local)) == nil)
        // The remote agent of the vault's own settings keeps its token.
        #expect(device.agentStore.loadOverride(for: server)?.remoteAgents.map(\.id) == ["remote-1"])
        #expect(try await device.agentToken(server) == "remote-token")
        #expect(try await device.agentToken(local) == nil)
        // The account, the history: moved with the support folder; the vault syncs on without a full run.
        #expect(FileSyncAccountStore(applicationSupport: device.support.url).load(vault: server)?.isEnabled == true)
        let moved = VaultSupportFolders.history(applicationSupport: device.support.url, vaultID: server)
        #expect(FileManager.default.contents(atPath: moved.appendingPathComponent("marker").path) == Data("v1".utf8))
        let report = try #require(model.session?.sync?.lastReport)
        #expect(report.uploaded.filter { !$0.hasPrefix(".note62/") }.isEmpty)
        #expect(report.downloaded.isEmpty)
        #expect(device.folder.exists("Remote.md"))
        #expect(await device.backend.server.data(SyncedMetadata.vaultIDFile) == SharedVaultID.encode(server))
        #expect(VaultIDAdoption.pending(applicationSupport: device.support.url).isEmpty)
        model.shutdown()
    }

    @Test func anAdoptionACrashInterruptedEndsWhenTheVaultOpens() async throws {
        let device = try await Device()
        let (local, server) = (device.local, device.server)
        let defaults = device.defaults.defaults
        defaults.set(Data("tabs".utf8), forKey: "workspace.\(local.uuidString)")
        let bookmark = try FakeBookmarks().service.make(device.folder.url)
        device.store.recents = [RecentVault(id: local, name: "Vault", bookmark: bookmark, lastOpened: Date())]
        device.store.lastVaultID = local
        // The crash: the secrets were copied and vault.json has the new ID, the app's steps did not run.
        try await VaultIDAdoptionSupport.copySecrets(
            from: local, to: server,
            sync: SyncServices(
                accounts: device.secrets, credentials: device.secrets, backend: device.backend, keys: device.keys))
        let tokens = RemoteAgentTokens(store: device.agentStore, secrets: device.agentSecrets)
        try await tokens.copy(from: local, to: server)
        struct Crash: Error {}
        #expect(throws: Crash.self) {
            try VaultIDAdoption.adopt(
                vaultAt: device.folder.url, from: local, to: server, applicationSupport: device.support.url,
                steps: [{ _, _ in throw Crash() }])
        }
        #expect(VaultIDAdoption.pending(applicationSupport: device.support.url).count == 1)

        let model = device.model()
        await model.restoreLastVault()
        #expect(model.session?.vault.id == server)
        #expect(VaultIDAdoption.pending(applicationSupport: device.support.url).isEmpty)
        #expect(device.store.recents.map(\.id) == [server])
        #expect(device.store.lastVaultID == server)
        #expect(defaults.data(forKey: "workspace.\(server.uuidString)") == Data("tabs".utf8))
        #expect(defaults.object(forKey: "workspace.\(local.uuidString)") == nil)
        #expect(try await device.secrets.secret(for: server) == testSecret)
        #expect(try await device.secrets.secret(for: local) == nil)
        #expect(try await device.agentToken(server) == "remote-token")
        #expect(try await device.agentToken(local) == nil)
        #expect(await eventually { model.session?.sync?.lastRun != nil })
        model.shutdown()
    }

    @Test func aKeychainThatRefusesLeavesTheVaultAsItWas() async throws {
        let device = try await Device()
        let local = device.local
        let model = device.model(credentials: RefusingCredentials(device.secrets))
        await model.open(folder: device.folder.url)
        // Closed and opened again under the old ID once; not tried again after the next runs.
        #expect(await eventually { model.vaultIDAdoption.failed == [local] && model.session != nil })
        #expect(model.session?.sync?.serverVaultID == device.server)
        #expect(model.session?.vault.id == local)
        #expect(try device.manifestID() == local)
        #expect(device.store.recents.map(\.id) == [local])
        #expect(try await device.secrets.secret(for: local) == testSecret)
        #expect(try await device.agentToken(local) == "remote-token")
        #expect(VaultIDAdoption.pending(applicationSupport: device.support.url).isEmpty)
        model.shutdown()
    }

    @Test func theSecretsOfAnAccountTheNewIDKeepsStayWithIt() async throws {
        let (old, new) = (UUID(), UUID())
        let stores = InMemorySyncStores()
        let keys = InMemoryVaultKeyStore()
        let sync = SyncServices(accounts: stores, credentials: stores, backend: MemorySyncBackend(), keys: keys)
        // The support folder of `new` has an account already; it wins the merge, so its secrets must stay.
        try stores.save(SyncAccount(kind: .webDAV, isEnabled: true, webDAVURL: "https://new.test/dav/"), vault: new)
        let kept = SyncSecret.webDAV(user: "new", password: "kept")
        try await stores.setSecret(kept, for: new)
        try await stores.setHeaderValues(["X-Team": "new"], for: new)
        let newKey = try VaultKey(rawBytes: Data(repeating: 2, count: 32))
        try await keys.saveKey(newKey, account: AdapterPreparation.keyAccount(new))
        try await stores.setSecret(testSecret, for: old)
        try await stores.setHeaderValues(["X-Team": "old"], for: old)
        try await keys.saveKey(
            try VaultKey(rawBytes: Data(repeating: 1, count: 32)), account: AdapterPreparation.keyAccount(old))

        try await VaultIDAdoptionSupport.copySecrets(from: old, to: new, sync: sync)
        #expect(try await stores.secret(for: new) == kept)
        #expect(try await stores.headerValues(for: new) == ["X-Team": "new"])
        let key = try await keys.loadKey(account: AdapterPreparation.keyAccount(new))
        #expect(key?.exportedBytes() == newKey.exportedBytes())
    }

    @Test func theRememberedVaultsGetTheNewIDOnce() {
        let (old, new) = (UUID(), UUID())
        let early = Date(timeIntervalSince1970: 10)
        let late = Date(timeIntervalSince1970: 20)
        let list = [
            RecentVault(id: new, name: "Copy", bookmark: Data(), lastOpened: early),
            RecentVault(id: old, name: "Vault", bookmark: Data(), lastOpened: late),
        ]
        let renamed = RecentVault.replacingID(old, with: new, in: list)
        #expect(renamed.map(\.id) == [new])
        #expect(renamed.map(\.name) == ["Vault"])
    }

    @Test func aKeyTheNewIDHasKeepsItsValue() {
        let (old, new) = (UUID(), UUID())
        let defaults = TestDefaults().defaults
        defaults.set("old", forKey: "workspace.\(old.uuidString)")
        defaults.set("new", forKey: "workspace.\(new.uuidString)")
        defaults.set(old.uuidString, forKey: "vaults.last")
        VaultIDAdoptionSupport.renameDefaults(defaults, from: old, to: new)
        #expect(defaults.string(forKey: "workspace.\(new.uuidString)") == "new")
        #expect(defaults.object(forKey: "workspace.\(old.uuidString)") == nil)
        #expect(defaults.string(forKey: "vaults.last") == new.uuidString)
        // Again (a crash after the step): nothing changes.
        VaultIDAdoptionSupport.renameDefaults(defaults, from: old, to: new)
        #expect(defaults.string(forKey: "workspace.\(new.uuidString)") == "new")
    }
}
