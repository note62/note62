import EditorKit
import Foundation
import SyncKit
import Testing
import VaultKit

@testable import SharedUI

@MainActor
@Suite struct SyncLifecycleTests {
    @Test func aFailedSaveOfTheAccountPutsTheOldSecretsBack() async throws {
        let rig = try await Rig()
        let accounts = FailingAccounts(rig.stores)
        let service = SyncService(
            vault: rig.vault,
            services: SyncServices(
                accounts: accounts, credentials: rig.stores, backend: rig.backend, keys: InMemoryVaultKeyStore(),
                schedule: fastSchedule))
        service.start()
        #expect(await eventually { service.indicator == .synced })
        let before = service.account
        var moved = before
        moved.webDAVURL = "https://other.example.test/dav/"
        moved = try await rig.backend.probe(moved, secret: testSecret)
        moved.isEnabled = true
        accounts.fails = true
        let replacement = SyncSecret.webDAV(user: "other", password: "password-of-another-server")
        await #expect(throws: (any Error).self) { try await service.save(moved, secret: replacement) }
        #expect(try await rig.stores.secret(for: rig.vault.id) == testSecret)
        #expect(service.account == before)
        // The run that follows works with the account and the secrets that belong together.
        await service.syncNow()
        #expect(service.indicator == .synced)
        service.stop()
    }

    @Test func anotherUserOfTheSameServerStartsFromAnEmptyState() async throws {
        let rig = try await Rig()
        let service = rig.service()
        service.start()
        #expect(await eventually { service.indicator == .synced })
        #expect(await rig.backend.server.text("A.md") == "# A\n")
        // The other user sees an empty folder at the same address: their files are not "deleted by the first user".
        await rig.backend.server.remove("A.md")
        let other = SyncSecret.webDAV(user: "other", password: "password-of-another-user")
        try await service.save(service.account, secret: other)
        #expect(await eventually { service.indicator == .synced && service.runCount >= 2 })
        #expect(await rig.backend.server.text("A.md") == "# A\n")
        #expect(FileManager.default.fileExists(atPath: rig.folder.url.appendingPathComponent("A.md").path))
        service.stop()
    }

    @Test func theStateFolderFollowsThePrincipalNotThePassword() {
        let root = URL(fileURLWithPath: "/tmp/n62")
        let id = UUID()
        func folder(_ kind: SyncAdapterKind, _ principal: String) -> URL {
            LiveSyncBackend.stateFolder(applicationSupport: root, vault: id, kind: kind, principal: principal)
        }
        #expect(folder(.webDAV, "anna") == folder(.webDAV, "anna"))
        #expect(folder(.webDAV, "anna") != folder(.webDAV, "bob"))
        #expect(folder(.webDAV, "anna") != folder(.s3, "anna"))
        #expect(!folder(.webDAV, "anna").path.contains("anna"))
    }

    @Test func anEngineBuiltForTheOldSecretsIsNotKept() async throws {
        let rig = try await Rig()
        let backend = RecordingBackend(base: rig.backend)
        let service = SyncService(
            vault: rig.vault,
            services: SyncServices(
                accounts: rig.stores, credentials: rig.stores, backend: backend, keys: InMemoryVaultKeyStore(),
                schedule: fastSchedule))
        service.start()
        #expect(await eventually { backend.principals.count == 1 })
        // The first engine is still being built when the user saves another account.
        let replacement = SyncSecret.webDAV(user: "other", password: "password-of-another-user")
        let account = service.account
        let saving = Task { @MainActor in try await service.save(account, secret: replacement) }
        try await Task.sleep(for: .milliseconds(100))
        backend.release()
        try await saving.value
        #expect(await eventually { service.indicator == .synced })
        #expect(backend.principals == ["tester", "other"])
        service.stop()
    }

    @Test func changesOfTheAccountAreAppliedOneAfterAnother() async throws {
        let rig = try await Rig(enabled: false)
        let credentials = SlowCredentials(rig.stores, slowUser: "a")
        let service = SyncService(
            vault: rig.vault,
            services: SyncServices(
                accounts: rig.stores, credentials: credentials, backend: rig.backend, keys: InMemoryVaultKeyStore(),
                schedule: fastSchedule))
        service.start()
        func account(_ url: String) async throws -> SyncAccount {
            let draft = SyncAccount(kind: .webDAV, isEnabled: false, webDAVURL: url)
            return try await rig.backend.probe(draft, secret: testSecret)
        }
        let first = try await account("https://a.example.test/dav/")
        let second = try await account("https://b.example.test/dav/")
        let one = Task { @MainActor in
            try await service.save(first, secret: .webDAV(user: "a", password: "password-a-password"))
        }
        try await Task.sleep(for: .milliseconds(30))
        let two = Task { @MainActor in
            try await service.save(second, secret: .webDAV(user: "b", password: "password-b-password"))
        }
        try await one.value
        try await two.value
        // The account and the secrets of the same save, not of two that got mixed.
        #expect(service.account.webDAVURL == "https://b.example.test/dav/")
        #expect(try await rig.stores.secret(for: rig.vault.id)?.identity == "b")
        #expect(rig.stores.load(vault: rig.vault.id)?.webDAVURL == "https://b.example.test/dav/")
        service.stop()
    }

    @Test func secretsOfAnotherKindDoNotTurnItOn() async throws {
        let rig = try await Rig(enabled: false)
        try await rig.stores.setSecret(
            .s3(accessKeyID: "AKIA", secretAccessKey: "not-a-real-secret-key"), for: rig.vault.id)
        let service = rig.service()
        service.start()
        await #expect(throws: SyncSetupError.missingCredentials) { try await service.setEnabled(true) }
        var enabled = service.account
        enabled.isEnabled = true
        await #expect(throws: SyncSetupError.missingCredentials) { try await service.save(enabled, secret: nil) }
        #expect(service.isEnabled == false)
        service.stop()
    }

    @Test func savingAnAccountForgetsTheFailuresOfTheOldOne() async throws {
        let rig = try await Rig()
        var slow = rig.services
        slow.schedule.backoffBase = .seconds(60)
        rig.backend.adapterHooks.setFault { _, _ in .networkBefore }
        let service = SyncService(vault: rig.vault, services: slow)
        service.start()
        #expect(await eventually { service.consecutiveFailures == 1 })
        rig.backend.adapterHooks.setFault(nil)
        try await service.save(service.account, secret: nil)
        #expect(await eventually { service.indicator == .synced })
        #expect(service.consecutiveFailures == 0)
        service.stop()
    }

    @Test func aConfirmedManualRunIsNotLostBehindTheRunThatWasGoing() async throws {
        let rig = try await Rig()
        let probe = ListProbe()
        rig.backend.adapterHooks.setInterleave { operation, _ in
            if operation == "list" { await probe.enter() }
        }
        let service = rig.service()
        service.start()
        #expect(await eventually { probe.calls == 1 })
        let confirmed = Task { @MainActor in await service.syncNow(allowMassDeletion: true) }
        try await Task.sleep(for: .milliseconds(100))
        probe.release()
        await confirmed.value
        #expect(service.runCount == 2)
        service.stop()
    }

    @Test func aSessionClosedWhileItScansNeverStartsTheSynchronization() async throws {
        let rig = try await Rig()
        let session = VaultSession(vault: rig.vault, watcherBackend: .polling(interval: 0.05), sync: rig.services)
        let starting = Task { @MainActor in await session.start() }
        await Task.yield()
        session.stop()
        await starting.value
        let service = try #require(session.sync)
        try await Task.sleep(for: .milliseconds(200))
        #expect(service.runCount == 0)
        // Another window attaches and detaches: nothing is left over from the one that was closed.
        let other = VaultSession(vault: rig.vault, watcherBackend: .polling(interval: 0.05), sync: rig.services)
        await other.start()
        #expect(await eventually { service.indicator == .synced })
        other.stop()
        let runs = service.runCount
        service.vaultDidChange([.rescan])
        try await Task.sleep(for: .milliseconds(250))
        #expect(service.runCount == runs)
    }
}

/// An account store that can be told to fail (a full disk, no permission).
private final class FailingAccounts: SyncAccountStore, @unchecked Sendable {
    private let base: InMemorySyncStores
    private let lock = NSLock()
    private var failing = false

    init(_ base: InMemorySyncStores) { self.base = base }

    var fails: Bool {
        get { lock.withLock { failing } }
        set { lock.withLock { failing = newValue } }
    }

    func load(vault: UUID) -> SyncAccount? { base.load(vault: vault) }

    func save(_ account: SyncAccount, vault: UUID) throws {
        if fails { throw CocoaError(.fileWriteOutOfSpace) }
        try base.save(account, vault: vault)
    }
}

/// Secrets of which writing one user's is slow, so that two saves can overlap.
private struct SlowCredentials: SyncCredentialStore {
    let base: InMemorySyncStores
    let slowUser: String

    init(_ base: InMemorySyncStores, slowUser: String) {
        self.base = base
        self.slowUser = slowUser
    }

    func secret(for vault: UUID) async throws -> SyncSecret? { try await base.secret(for: vault) }

    func setSecret(_ secret: SyncSecret, for vault: UUID) async throws {
        if secret.identity == slowUser { try await Task.sleep(for: .milliseconds(200)) }
        try await base.setSecret(secret, for: vault)
    }

    func removeSecret(for vault: UUID) async throws { try await base.removeSecret(for: vault) }
}

/// Records for whom the engines are built and holds the first build until released.
private final class RecordingBackend: SyncBackend, @unchecked Sendable {
    private let base: MemorySyncBackend
    private let lock = NSLock()
    private var recorded: [String] = []
    private var held: CheckedContinuation<Void, Never>?
    private var released = false

    init(base: MemorySyncBackend) { self.base = base }

    var principals: [String] { lock.withLock { recorded } }

    func release() {
        let waiting = lock.withLock { () -> CheckedContinuation<Void, Never>? in
            released = true
            defer { held = nil }
            return held
        }
        waiting?.resume()
    }

    func probe(_ account: SyncAccount, secret: SyncSecret) async throws -> SyncAccount {
        try await base.probe(account, secret: secret)
    }

    func makeAdapter(account: SyncAccount, vault: Vault) async throws -> any SyncAdapter {
        try await base.makeAdapter(account: account, vault: vault)
    }

    func makeEngine(
        account: SyncAccount, vault: Vault, principal: String, allowMassDeletion: Bool,
        preparation: AdapterPreparation
    ) async throws -> SyncEngine {
        let first = lock.withLock { () -> Bool in
            recorded.append(principal)
            return recorded.count == 1
        }
        if first {
            await withCheckedContinuation { continuation in
                let resume = lock.withLock { () -> Bool in
                    if released { return true }
                    held = continuation
                    return false
                }
                if resume { continuation.resume() }
            }
        }
        return try await base.makeEngine(
            account: account, vault: vault, principal: principal, allowMassDeletion: allowMassDeletion,
            preparation: preparation)
    }
}
