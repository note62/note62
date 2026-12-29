import Foundation
@_spi(Testing) import LockKit
import Testing
import VaultKit

@testable import SharedUI
@testable import SyncKit

/// One phone: the folder of its vaults, its stores and keys, and a connection to the server in memory.
@MainActor
private struct Phone {
    let documents: TempFolder
    let support: TempFolder
    let stores = InMemorySyncStores()
    let credentials: HookedCredentials
    let keys: any VaultKeyStore
    let backend: MemorySyncBackend
    let services: SyncServices

    init(
        server: InMemoryRemoteServer, keys: any VaultKeyStore = InMemoryVaultKeyStore(),
        hooks: AdapterHooks = AdapterHooks(), lockSupport: (@Sendable (Vault) -> SyncLockSupport)? = nil,
        maximumFileSize: Int64? = nil
    ) throws {
        documents = try TempFolder()
        support = try TempFolder()
        self.keys = keys
        credentials = HookedCredentials(base: stores)
        var memory = MemorySyncBackend(server: server, hooks: hooks, deviceName: "Phone")
        memory.lockSupport = lockSupport
        if let maximumFileSize { memory.maximumFileSize = maximumFileSize }
        backend = memory
        services = SyncServices(
            accounts: FileSyncAccountStore(applicationSupport: support.url), credentials: credentials, backend: backend,
            keys: keys, encryption: fastEncryption, schedule: fastSchedule, firstSync: .ask)
    }

    func model(expensive: Bool = false) async -> ConnectServerVaultModel {
        let model = ConnectServerVaultModel(
            documents: documents.url, services: services, applicationSupport: support.url,
            isExpensive: { expensive })
        await model.prepare()
        model.name = "Test Vault"
        model.settings?.webDAVURL = "https://example.test/dav/"
        model.settings?.user = "tester"
        model.settings?.password = "correct-horse-battery"
        return model
    }

    var folders: [String] { (try? FileManager.default.contentsOfDirectory(atPath: documents.url.path)) ?? [] }

    var supportFiles: [String] {
        FileManager.default.enumerator(atPath: support.url.path)?.compactMap { $0 as? String }
            .filter { $0.hasSuffix(".json") } ?? []
    }

    /// The service of the vault as the app makes it when it opens the folder.
    func opened(_ folder: URL) throws -> SyncService {
        let service = SyncService(vault: try Vault.open(at: folder), services: services)
        service.start()
        return service
    }
}

/// The stores of a phone with a hook on reading the secret, for what happens while it is being read.
private final class HookedCredentials: SyncCredentialStore, @unchecked Sendable {
    let base: InMemorySyncStores
    var onSecret: (@Sendable () -> Void)?

    init(base: InMemorySyncStores) { self.base = base }

    func secret(for vault: UUID) async throws -> SyncSecret? {
        onSecret?()
        return try await base.secret(for: vault)
    }

    func setSecret(_ secret: SyncSecret, for vault: UUID) async throws {
        try await base.setSecret(secret, for: vault)
    }

    func removeSecret(for vault: UUID) async throws { try await base.removeSecret(for: vault) }

    func headerValues(for vault: UUID) async throws -> [String: String] { try await base.headerValues(for: vault) }

    func setHeaderValues(_ values: [String: String], for vault: UUID) async throws {
        try await base.setHeaderValues(values, for: vault)
    }
}

private func serverWithNotes() async -> InMemoryRemoteServer {
    let server = InMemoryRemoteServer()
    _ = await server.put("One.md", "one")
    _ = await server.put("Folder/Two.md", "two")
    return server
}

/// Another device locked `Secret.md`; a third one uploaded a readable version of it afterwards.
private func serverWithLateUpload(tooLarge: Bool = false, lateUpload: Bool = true) async throws -> (
    server: InMemoryRemoteServer, lock: @Sendable (Vault) -> SyncLockSupport
) {
    let server = await serverWithNotes()
    let created = try LockKeyFile.create(
        password: "pw", suite: .classical, withRecovery: false,
        kdf: KDFParameters.argon2id(timeCost: 1, memoryKiB: 8, parallelism: 1, salt: Data(repeating: 7, count: 16)),
        policy: .testing, random: SystemLockRandom())
    let other = try TempFolder()
    let storage = LockKeyStorage(vaultRoot: other.url)
    try storage.save(created.file)
    try storage.save(try LockedIndex(primaryKid: created.file.kid))
    let keyFile = ".note62/lock-keys/\(created.file.kid).json"
    for path in [".note62/locked.json", keyFile] {
        _ = await server.put(path, try Data(contentsOf: other.url.appendingPathComponent(path)))
    }
    var items = [LockJournalRecord.Item(from: "Secret.md", to: "Secret.md.n62lock", mode: .inPlace)]
    if tooLarge {
        items.append(.init(from: "Large.md", to: "Large.md.n62lock", mode: .inPlace))
        let large = Data(repeating: 1, count: 20_000)
        _ = await server.put("Large.md.n62lock", try LockedFile.encrypt(large, to: created.unlocked.publicKey))
        _ = await server.put("Large.md", Data("late upload".utf8))
    }
    let record = try LockJournalRecord.transition(
        .lock, items: items, device: "mac", time: Date(timeIntervalSince1970: 1_800_000_000))
    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .iso8601
    _ = await server.put(record.relativePath, try encoder.encode(record))
    _ = await server.put(
        "Secret.md.n62lock", try LockedFile.encrypt(Data("secret".utf8), to: created.unlocked.publicKey))
    if lateUpload { _ = await server.put("Secret.md", Data("late upload".utf8)) }
    let publicKey = created.unlocked.publicKey
    let kid = created.file.kid
    return (
        server,
        { _ in
            SyncLockSupport(
                deviceID: "phone", encrypt: { try? LockedFile.encrypt($0, to: publicKey) }, hasKey: { $0 == kid })
        }
    )
}

/// A shared key store that can stop in the middle of a lookup and knows which keys this device keeps.
private actor SuspendingKeyStore: SharedVaultKeyStore {
    private let base: SharingKeyStore
    private var gated = false
    private var held: CheckedContinuation<Void, Never>?
    private(set) var accounts: Set<String> = []

    init(base: SharingKeyStore) { self.base = base }

    var isHolding: Bool { held != nil }

    func hold() { gated = true }

    func release() {
        gated = false
        held?.resume()
        held = nil
    }

    func loadKey(account: String) async throws -> VaultKey? { try await base.loadKey(account: account) }

    func saveKey(_ key: VaultKey, account: String) async throws {
        accounts.insert(account)
        try await base.saveKey(key, account: account)
    }

    func removeKey(account: String) async throws {
        accounts.remove(account)
        try await base.removeKey(account: account)
    }

    func loadSharedKey(vaultID: String) async throws -> VaultKey? {
        if gated { await withCheckedContinuation { held = $0 } }
        return try await base.loadSharedKey(vaultID: vaultID)
    }

    func saveSharedKey(_ key: VaultKey, vaultID: String) async throws {
        try await base.saveSharedKey(key, vaultID: vaultID)
    }

    func removeSharedKey(vaultID: String) async throws { try await base.removeSharedKey(vaultID: vaultID) }
}

private func text(_ folder: URL, _ path: String) -> String? {
    try? String(contentsOf: folder.appendingPathComponent(path), encoding: .utf8)
}

/// An encrypted server with one note and the Mac that set it up.
private struct EncryptedServer {
    let server: InMemoryRemoteServer
    let recovery: RecoveryKey
    let mac: EncryptionClient
}

@MainActor
private func encryptedServer(keys: any VaultKeyStore = InMemoryVaultKeyStore()) async throws -> EncryptedServer {
    let server = InMemoryRemoteServer()
    let mac = try EncryptionClient(server: server, files: ["Secret.md": "secret"], keys: keys)
    let recovery = try await mac.setUpEncryption()
    mac.service.start()
    await mac.service.syncNow()
    mac.service.stop()
    return EncryptedServer(server: server, recovery: recovery, mac: mac)
}

private func done(_ model: ConnectServerVaultModel) async -> URL? {
    if case .done(let folder) = await model.step { return folder }
    return nil
}

@MainActor
@Suite struct ConnectServerVaultTests {
    @Test func plainServerIsDownloadedWithoutAnyWrite() async throws {
        let server = await serverWithNotes()
        let before = await server.snapshot
        let phone = try Phone(server: server)
        let model = await phone.model()

        await model.connect()
        let folder = try #require(await done(model))
        #expect(folder.lastPathComponent == "Test Vault")
        #expect(phone.folders == ["Test Vault"])
        #expect(try Vault.open(at: folder).name == "Test Vault")
        // No welcome note, no PARA folders, and the account waits for the download.
        #expect(text(folder, "One.md") == nil)
        let service = try phone.opened(folder)
        #expect(service.isInitialDownloadPending)

        await service.syncNow()

        #expect(text(folder, "One.md") == "one")
        #expect(text(folder, "Folder/Two.md") == "two")
        #expect(service.firstSyncQuestion == nil)
        #expect(!service.isInitialDownloadPending)
        #expect(await server.snapshot.filter { $0.key != SyncedMetadata.vaultIDFile } == before)
        service.stop()
    }

    @Test func serverIsOnlyReadUntilEverythingArrived() async throws {
        let server = await serverWithNotes()
        let hooks = AdapterHooks()
        let phone = try Phone(server: server, hooks: hooks)
        let model = await phone.model()
        await model.connect()
        let folder = try #require(await done(model))
        let before = await server.snapshot
        hooks.setFault { operation, path in operation == "read" && path == "Folder/Two.md" ? .networkBefore : nil }
        let service = try phone.opened(folder)

        await service.syncNow()
        #expect(service.isInitialDownloadPending)
        #expect(text(folder, "Folder/Two.md") == nil)

        // What the person writes meanwhile stays here until the rest has arrived.
        try Data("changed".utf8).write(to: folder.appendingPathComponent("One.md"))
        try Data("new".utf8).write(to: folder.appendingPathComponent("Mine.md"))
        await service.syncNow()
        #expect(service.isInitialDownloadPending)
        #expect(await server.snapshot == before)

        // The interrupted download goes on the next time, also in a new start of the app.
        service.stop()
        hooks.setFault(nil)
        let again = try phone.opened(folder)
        await again.syncNow()
        #expect(text(folder, "Folder/Two.md") == "two")
        #expect(!again.isInitialDownloadPending)
        await again.syncNow()
        #expect(await server.text("One.md") == "changed")
        #expect(await server.text("Mine.md") == "new")
        again.stop()
    }

    @Test func expensiveConnectionAsksBeforeTheDownload() async throws {
        let phone = try Phone(server: await serverWithNotes())
        let model = await phone.model(expensive: true)

        await model.connect()
        #expect(model.step == .confirmDownload(RemoteTotals(files: 2, bytes: 6)))
        #expect(phone.folders.first?.hasPrefix(".connect-") == true)

        await model.confirmDownload()
        #expect(await done(model) != nil)
    }

    @Test func cancelWhileTurningOnLeavesNothing() async throws {
        let phone = try Phone(server: await serverWithNotes())
        let model = await phone.model(expensive: true)
        let vault = try #require(model.settings?.service.vault.id)
        await model.connect()
        phone.credentials.onSecret = { withUnsafeCurrentTask { $0?.cancel() } }

        await Task { await model.confirmDownload() }.value
        phone.credentials.onSecret = nil
        #expect(await done(model) == nil)
        await model.discard()

        #expect(phone.folders.isEmpty)
        #expect(try await phone.stores.secret(for: vault) == nil)
    }

    @Test func twoSetupsAtOnceKeepTheirFolders() async throws {
        let phone = try Phone(server: await serverWithNotes())

        async let first = phone.model()
        async let second = phone.model()
        let models = await [first, second]

        #expect(phone.folders.count == 2)
        for model in models { await model.discard() }
        #expect(phone.folders.isEmpty)
    }

    @Test func closingWhileThePreparationRunsLeavesNothing() async throws {
        let phone = try Phone(server: await serverWithNotes())
        let model = ConnectServerVaultModel(
            documents: phone.documents.url, services: phone.services, applicationSupport: phone.support.url,
            isExpensive: { false })

        let preparation = Task { await model.prepare() }
        await Task.yield()
        await model.discard()
        await preparation.value

        #expect(phone.folders.isEmpty)
        #expect(model.settings == nil)
    }

    @Test func heldBackLockFilesKeepTheDownloadGoing() async throws {
        let phone = try Phone(server: await serverWithNotes())
        let model = await phone.model()
        let service = try #require(model.settings?.service)
        try await service.beginInitialDownload()

        var report = SyncReport()
        report.lockDeferred = ["Note.md"]
        #expect(!service.finishInitialDownload(after: report))
        #expect(service.isInitialDownloadPending)
        report.lockDeferred = []
        #expect(service.finishInitialDownload(after: report))
        await model.discard()
    }

    /// The lock of another device with a late readable upload: the repair deletes on the server, which is refused.
    @Test func refusedLockRepairDoesNotKeepTheDownloadGoing() async throws {
        let (server, lock) = try await serverWithLateUpload()
        let phone = try Phone(server: server, lockSupport: lock)
        let model = await phone.model()
        await model.connect()
        let folder = try #require(await done(model))
        let before = await server.snapshot
        let service = try phone.opened(folder)

        // The first run brings the encrypted note, the readable file waits for it.
        await service.syncNow()
        #expect(service.isInitialDownloadPending)
        // The second one repairs the lock as far as a download may: the deletion on the server is refused.
        await service.syncNow()
        #expect(!service.isInitialDownloadPending)
        // Still reported, as an ordinary synchronization reports a held file, and nothing was written meanwhile.
        #expect(service.deferredFiles == ["Secret.md"])
        #expect(await server.snapshot == before)
        service.stop()
    }

    /// A file held for another reason (here: its encrypted twin is over the size limit) keeps the download pending.
    @Test func missingFileKeepsTheDownloadGoingBesideARefusedLockRepair() async throws {
        let (server, lock) = try await serverWithLateUpload(tooLarge: true)
        let phone = try Phone(server: server, lockSupport: lock, maximumFileSize: 10_000)
        let model = await phone.model()
        await model.connect()
        let folder = try #require(await done(model))
        let service = try phone.opened(folder)

        await service.syncNow()
        await service.syncNow()
        #expect(service.deferredFiles.sorted() == ["Large.md", "Secret.md"])
        #expect(service.isInitialDownloadPending)
        service.stop()
    }

    /// The lookup of the shared key runs beside the task that Cancel cancels: the removal has to wait for it.
    @Test func cancelWhileTheSharedKeyIsBeingAdoptedLeavesNoKeyAndNoAccount() async throws {
        let iCloud = FakeICloudKeychain()
        let encrypted = try await encryptedServer(keys: SharingKeyStore(iCloud: iCloud))
        let keys = SuspendingKeyStore(base: SharingKeyStore(iCloud: iCloud))
        let phone = try Phone(server: encrypted.server, keys: keys)
        let model = await phone.model()
        await model.connect()
        #expect(model.step == .password)
        try await encrypted.mac.service.setKeyShared(true)
        await keys.hold()

        let lookup = Task { await model.lookForSharedKey() }
        while await !keys.isHolding { await Task.yield() }
        let cancel = Task { await model.discard() }
        try await Task.sleep(for: .milliseconds(200))
        await keys.release()
        await lookup.value
        await cancel.value

        #expect(await keys.accounts.isEmpty)
        #expect(phone.folders.isEmpty)
        #expect(phone.supportFiles.isEmpty)
    }

    @Test func aLockKeyThatCouldNotBeDownloadedKeepsTheDownloadGoing() async throws {
        let (server, lock) = try await serverWithLateUpload(lateUpload: false)
        let hooks = AdapterHooks()
        let phone = try Phone(server: server, hooks: hooks, lockSupport: lock)
        let model = await phone.model()
        await model.connect()
        let folder = try #require(await done(model))
        hooks.setFault { operation, path in
            operation == "read" && path.hasPrefix(".note62/lock-keys/") ? .refused : nil
        }
        let service = try phone.opened(folder)

        await service.syncNow()
        await service.syncNow()
        // Among them may be a refused upload of this device, which does not count.
        #expect(service.lockMetadataFailures.contains { $0.hasPrefix(".note62/lock-keys/") })
        #expect(service.isInitialDownloadPending)

        hooks.setFault(nil)
        await service.syncNow()
        #expect(!service.isInitialDownloadPending)
        service.stop()
    }

    /// Every field of a report either keeps the download pending or is left out with a reason: a field added to
    /// `SyncReport` fails here until it is placed.
    @Test func everyFieldOfTheReportKeepsTheDownloadGoingOrIsLeftOutForAReason() async throws {
        let failure = SyncReport.Failure(path: "A.md", message: "boom")
        let blocking: [String: (inout SyncReport) -> Void] = [
            "failed": { $0.failed = [failure] },
            "deferred": { $0.deferred = ["A.md"] },
            "notDownloaded": { $0.notDownloaded = ["A.md"] },
            "lockDeferred": { $0.lockDeferred = ["A.md"] },
            "lockJournalFailures": { $0.lockJournalFailures = [failure] },
            "journalFailures": { $0.journalFailures = [failure] },
        ]
        // What arrived or was done, what waiting cannot bring, and what only describes the run.
        let done = "something that was done, nothing is missing"
        let never = "waiting does not bring it, the person has to act; shown as after any synchronization"
        let about = "describes the run, not a file"
        let leftOut: [String: String] = [
            "uploaded": done, "downloaded": done, "deletedRemote": done, "deletedLocal": done,
            "removedStarterFiles": done, "trashedForServer": done, "moved": done, "foldersCreatedRemote": done,
            "foldersCreatedLocal": done, "foldersDeletedRemote": done, "foldersDeletedLocal": done,
            "merged": done, "conflicts": done, "lockErased": done,
            "skipped": never, "collisions": never, "listingIssues": never,
            "lockRefused": "only excuses the held files whose deletion this download refused",
            "listingWasComplete": about, "stateWasReset": about, "sharedVaultIDFailure": about,
            "journalsRefused": about,
        ]
        let fields = Set(Mirror(reflecting: SyncReport()).children.compactMap(\.label))
        #expect(fields == Set(blocking.keys).union(leftOut.keys))
        #expect(Set(blocking.keys).isDisjoint(with: leftOut.keys))

        let phone = try Phone(server: await serverWithNotes())
        let model = await phone.model()
        let service = try #require(model.settings?.service)
        try await service.beginInitialDownload()
        for (field, change) in blocking {
            var report = SyncReport()
            change(&report)
            #expect(!service.finishInitialDownload(after: report), "\(field)")
        }
        var report = SyncReport()
        report.skipped = ["Large.md"]
        report.collisions = [["A.md", "a.md"]]
        #expect(service.finishInitialDownload(after: report))
        await model.discard()
    }

    @Test func emptyServerOffersNoDownloadAndLeavesNothing() async throws {
        let server = InMemoryRemoteServer()
        let phone = try Phone(server: server)
        let model = await phone.model()
        let vault = try #require(model.settings?.service.vault.id)

        await model.connect()
        #expect(model.step == .emptyServer)
        await model.discard()

        #expect(phone.folders.isEmpty)
        #expect(phone.supportFiles.isEmpty)
        #expect(try await phone.stores.secret(for: vault) == nil)
        #expect(await server.paths().isEmpty)
    }

    @Test func failedConnectionLeavesNothing() async throws {
        let hooks = AdapterHooks()
        hooks.setFault { operation, _ in operation == "list" ? .networkBefore : nil }
        let phone = try Phone(server: await serverWithNotes(), hooks: hooks)
        let model = await phone.model()
        let vault = try #require(model.settings?.service.vault.id)

        await model.connect()
        #expect(model.step == .form)
        #expect(model.connectionFailure != nil || model.setupError != nil)
        await model.discard()

        #expect(phone.folders.isEmpty)
        #expect(phone.supportFiles.isEmpty)
        #expect(try await phone.stores.secret(for: vault) == nil)
    }

    @Test func takenNameIsRefused() async throws {
        let phone = try Phone(server: await serverWithNotes())
        try FileManager.default.createDirectory(
            at: phone.documents.url.appendingPathComponent("Test Vault"), withIntermediateDirectories: false)
        let model = await phone.model()

        await model.connect()
        #expect(model.step == .form)
        #expect(model.failure != nil)
    }

    @Test func leftoverOfAnEndedAppIsRemoved() async throws {
        let phone = try Phone(server: await serverWithNotes())
        let left = phone.documents.url.appendingPathComponent(".connect-leftover", isDirectory: true)
        try FileManager.default.createDirectory(at: left, withIntermediateDirectories: false)
        let vault = try Vault.open(at: left)
        try await phone.stores.setSecret(testSecret, for: vault.id)

        let model = await phone.model()

        #expect(!phone.folders.contains(".connect-leftover"))
        #expect(try await phone.stores.secret(for: vault.id) == nil)
        await model.discard()
        #expect(phone.folders.isEmpty)
    }

    @Test func wrongPasswordChangesNothingAndTheRightOneDownloads() async throws {
        let server = try await encryptedServer().server
        let before = await server.snapshot
        let phone = try Phone(server: server)
        let model = await phone.model()
        await model.connect()
        #expect(model.step == .password)

        model.password = otherVaultPassword
        await model.unlock()
        #expect(model.step == .password)
        #expect(model.setupError == .encryption(.wrongPassword))

        model.password = testVaultPassword
        await model.unlock()
        let folder = try #require(await done(model))
        let service = try phone.opened(folder)
        await service.syncNow()
        #expect(text(folder, "Secret.md") == "secret")
        #expect(!service.isInitialDownloadPending)
        #expect(await server.snapshot.filter { before[$0.key] != nil } == before)
        service.stop()
    }

    @Test func recoveryKeyOpensTheVaultWithoutChangingTheServer() async throws {
        let encrypted = try await encryptedServer()
        let server = encrypted.server
        let before = await server.snapshot
        let phone = try Phone(server: server)
        let model = await phone.model()
        await model.connect()

        model.usesRecoveryKey = true
        model.recoveryPhrase = encrypted.recovery.phrase
        await model.unlock()

        #expect(await done(model) != nil)
        #expect(await server.snapshot == before)
    }

    @Test func sharedKeyAsksForNoPassword() async throws {
        let iCloud = FakeICloudKeychain()
        let encrypted = try await encryptedServer(keys: SharingKeyStore(iCloud: iCloud))
        let server = encrypted.server
        try await encrypted.mac.service.setKeyShared(true)
        let phone = try Phone(server: server, keys: SharingKeyStore(iCloud: iCloud))
        let model = await phone.model()

        await model.connect()

        #expect(await done(model) != nil)
    }
}
