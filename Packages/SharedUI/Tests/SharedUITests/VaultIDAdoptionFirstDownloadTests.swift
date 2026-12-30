import Foundation
import SyncKit
import Testing
import VaultKit

@testable import SharedUI

/// The server in memory with the sync state in files, as the live backend keeps it: the state moves with the support
/// folder of the vault.
struct StoredStateBackend: SyncBackend {
    let memory: MemorySyncBackend
    let applicationSupport: URL

    func probe(_ account: SyncAccount, secret: SyncSecret) async throws -> SyncAccount {
        try await memory.probe(account, secret: secret)
    }

    func makeAdapter(account: SyncAccount, vault: Vault) async throws -> any SyncAdapter {
        try await memory.makeAdapter(account: account, vault: vault)
    }

    func makeEngine(
        account: SyncAccount, vault: Vault, principal: String, allowMassDeletion: Bool,
        preparation: AdapterPreparation
    ) async throws -> SyncEngine {
        var options = SyncOptions(deviceName: "Test")
        options.vaultID = vault.id
        return SyncEngine(
            local: VaultLocalStore(vault: vault),
            adapter: try await preparation.prepare(try await makeAdapter(account: account, vault: vault)),
            storage: LiveSyncBackend.stateStorage(
                applicationSupport: applicationSupport, vault: vault, kind: account.kind, principal: principal),
            options: options)
    }
}

/// A server vault that is known on the device is connected again into another folder (#1008, #1214): what the device
/// knows about the first folder never decides about the files of the second one.
@MainActor
@Suite struct VaultIDAdoptionFirstDownloadTests {
    @MainActor struct Device {
        let known: TempFolder
        let folder: TempFolder
        let support: TempFolder
        let store = InMemoryVaultStore()
        let secrets = InMemorySyncStores()
        let defaults = TestDefaults()
        let server = InMemoryRemoteServer()
        let hooks = AdapterHooks()

        init() async throws {
            known = try TempFolder()
            folder = try TempFolder()
            support = try TempFolder()
            for name in ["One", "Two", "Three"] { _ = await server.put("\(name).md", name) }
        }

        var accounts: FileSyncAccountStore { FileSyncAccountStore(applicationSupport: support.url) }

        /// Gives the vault in `folder` an account of the server and returns the ID of the vault.
        func connect(_ folder: TempFolder, firstDownload: Bool) async throws -> UUID {
            let id = try Vault.open(at: folder.url).id
            let address = SyncAccount(kind: .webDAV, isEnabled: true, webDAVURL: "https://example.test/dav/")
            var account = try await MemorySyncBackend(server: server).probe(address, secret: testSecret)
            account.isEnabled = true
            account.initialDownloadPending = firstDownload
            try accounts.save(account, vault: id)
            try await secrets.setSecret(testSecret, for: id)
            return id
        }

        func model() -> AppModel {
            let backend = StoredStateBackend(
                memory: MemorySyncBackend(server: server, hooks: hooks), applicationSupport: support.url)
            return AppModel(
                store: store, bookmarks: FakeBookmarks().service,
                welcomeNote: { WelcomeNote(fileName: "w.md", text: "w") }, watcherBackend: .polling(interval: 0.1),
                indexLocation: .none,
                syncServices: SyncServices(
                    accounts: accounts, credentials: secrets, backend: backend, keys: InMemoryVaultKeyStore(),
                    schedule: fastSchedule),
                applicationSupport: support.url, defaults: defaults.defaults)
        }
    }

    /// `firstDownload`: connected as on the iPhone, where the server is only read until everything has arrived;
    /// without it as on the Mac, where the synchronization is turned on in an empty folder.
    @Test(arguments: [true, false])
    func aFileThatDidNotArriveStaysOnTheServer(firstDownload: Bool) async throws {
        let device = try await Device()
        let shared = try await device.connect(device.known, firstDownload: false)
        let first = device.model()
        await first.open(folder: device.known.url)
        await first.session?.sync?.syncNow()
        #expect(device.known.exists("Two.md"))
        #expect(await device.server.data(SyncedMetadata.vaultIDFile) == SharedVaultID.encode(shared))
        first.shutdown()

        let own = try await device.connect(device.folder, firstDownload: firstDownload)
        #expect(own != shared)
        device.hooks.setFault { operation, path in operation == "read" && path == "Two.md" ? .refused : nil }
        let model = device.model()
        await model.open(folder: device.folder.url)
        #expect(await eventually { device.folder.exists("Three.md") && model.session?.sync?.lastRun != nil })
        // Time for an adoption that must not come before the download is complete.
        let adopted = await eventually(timeout: firstDownload ? 1 : 20) { model.session?.vault.id == shared }
        #expect(adopted == !firstDownload)
        #expect(await eventually { model.session?.sync?.lastRun != nil })
        await model.session?.sync?.syncNow()
        await model.session?.sync?.syncNow()
        #expect(!device.folder.exists("Two.md"))
        #expect(await device.server.text("Two.md") == "Two")
        #expect(model.session?.sync?.isInitialDownloadPending == firstDownload)

        // The file arrives, and only then the vault takes the ID of the server.
        device.hooks.setFault(nil)
        // Twice: the first call can only wait for a run that began before the file was readable.
        await model.session?.sync?.syncNow()
        await model.session?.sync?.syncNow()
        #expect(await eventually { model.session?.vault.id == shared && model.session?.sync?.lastRun != nil })
        #expect(device.folder.exists("Two.md"))
        #expect(model.session?.sync?.isInitialDownloadPending == false)
        for name in ["One", "Two", "Three"] { #expect(await device.server.text("\(name).md") == name) }
        #expect(device.accounts.load(vault: shared)?.isEnabled == true)
        model.shutdown()
    }
}
