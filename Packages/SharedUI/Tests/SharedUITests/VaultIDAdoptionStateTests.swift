import Foundation
import IndexKit
import SyncKit
import Testing
import VaultKit

@testable import SharedUI

/// Holds the first run of a server in memory until the test lets it go.
private final class RunGate: @unchecked Sendable {
    private let lock = NSLock()
    private var isOpen = false

    func open() { lock.withLock { isOpen = true } }

    func wait() async {
        while !lock.withLock({ isOpen }) { try? await Task.sleep(for: .milliseconds(10)) }
    }
}

/// Secrets whose writing waits for the gate: an adoption that has begun copying them is held there.
private final class GatedCredentials: SyncCredentialStore, @unchecked Sendable {
    let inner: InMemorySyncStores
    let gate = RunGate()
    private let lock = NSLock()
    private var waiting = false
    init(_ inner: InMemorySyncStores) { self.inner = inner }
    var isWaiting: Bool { lock.withLock { waiting } }
    func secret(for vault: UUID) async throws -> SyncSecret? { try await inner.secret(for: vault) }
    func setSecret(_ secret: SyncSecret, for vault: UUID) async throws {
        lock.withLock { waiting = true }
        await gate.wait()
        try await inner.setSecret(secret, for: vault)
    }
    func removeSecret(for vault: UUID) async throws { try await inner.removeSecret(for: vault) }
    func headerValues(for vault: UUID) async throws -> [String: String] { try await inner.headerValues(for: vault) }
    func setHeaderValues(_ values: [String: String], for vault: UUID) async throws {
        try await inner.setHeaderValues(values, for: vault)
    }
}

/// What the adoption of the shared vault ID (#1008) must carry along besides the settings and the secrets: the
/// index, the versions a save is still writing, and the windows of the vault.
@MainActor
@Suite struct VaultIDAdoptionStateTests {
    typealias Device = VaultIDAdoptionAppTests.Device

    @Test func theIndexIsNotBuiltAnewForTheNewID() async throws {
        let device = try await Device()
        let (local, server) = (device.local, device.server)
        let support = device.support.url
        let folder = { (id: UUID) in
            VaultSupportFolders.root(applicationSupport: support, vaultID: id).appendingPathComponent("index")
        }
        try await VaultIndex.open(vault: Vault.open(at: device.folder.url), directory: folder(local)).close()
        try VaultIDAdoption.adopt(
            vaultAt: device.folder.url, from: local, to: server, applicationSupport: support,
            steps: [VaultIDAdoptionSupport.indexStep(applicationSupport: support)])
        let reopened = try Vault.open(at: device.folder.url)
        #expect(reopened.id == server)
        let index = try VaultIndex.open(vault: reopened, directory: folder(server))
        #expect(!index.wasRebuilt)
        try index.close()
    }

    @Test func theWindowThatIsLeftAdoptsTheID() async throws {
        let device = try await Device()
        let gate = RunGate()
        device.backend.adapterHooks.setInterleave { _, _ in await gate.wait() }
        let first = device.model()
        await first.open(folder: device.folder.url)
        let second = device.model()
        await second.open(folder: device.folder.url)
        #expect(first.session?.sync === second.session?.sync)
        second.closeVault()
        gate.open()
        #expect(await eventually { first.session?.vault.id == device.server })
        #expect(try device.manifestID() == device.server)
        first.shutdown()
    }

    @Test func aWindowThatOpensTheVaultDuringTheAdoptionWaitsForTheNewID() async throws {
        let device = try await Device()
        let credentials = GatedCredentials(device.secrets)
        let first = device.model(credentials: credentials)
        await first.open(folder: device.folder.url)
        // The adoption has begun: it is copying the secrets.
        #expect(await eventually { credentials.isWaiting })
        let second = device.model()
        let opening = Task { await second.open(folder: device.folder.url) }
        try await Task.sleep(for: .milliseconds(300))
        // Held: the window waits, and nothing else changes the vault in the meantime.
        #expect(second.session == nil)
        #expect(try device.manifestID() == device.local)
        credentials.gate.open()
        await opening.value
        // The window did not open the vault under the ID that was going away.
        #expect(second.session?.vault.id == device.server)
        #expect(await eventually { first.session?.vault.id == device.server })
        #expect(first.session?.sync === second.session?.sync)
        first.shutdown()
        second.shutdown()
    }

    @Test func aVaultIsNotAdoptedWhileAnotherFolderWithTheNewIDIsOpen() async throws {
        let device = try await Device()
        // Another copy of the synchronized vault, which has the server's ID already, is open in another window.
        let copy = try TempFolder()
        try copy.write("Copy.md", "# Copy\n")
        let elsewhere = try TempFolder()
        try VaultIDAdoption.adopt(
            vaultAt: copy.url, from: Vault.open(at: copy.url).id, to: device.server,
            applicationSupport: elsewhere.url, steps: [])
        let other = device.model()
        await other.open(folder: copy.url)
        #expect(other.session?.vault.id == device.server)
        let model = device.model()
        await model.open(folder: device.folder.url)
        #expect(await eventually { model.session?.sync?.serverVaultID == device.server })
        // Runs that report the ID again do not adopt it either.
        try await Task.sleep(for: .milliseconds(500))
        #expect(model.session?.vault.id == device.local)
        #expect(try device.manifestID() == device.local)
        #expect(other.session?.sync?.vault.rootURL.standardizedFileURL == copy.url.standardizedFileURL)
        model.shutdown()
        other.shutdown()
    }

    @Test func aVersionASaveIsStillWritingMovesWithTheHistory() async throws {
        let device = try await Device()
        let gate = RunGate()
        device.backend.adapterHooks.setInterleave { _, _ in await gate.wait() }
        let model = device.model()
        await model.open(folder: device.folder.url)
        let old = VaultSupportFolders.history(applicationSupport: device.support.url, vaultID: device.local)
        var recorder = SaveVersionRecorder(directory: old, deviceName: "Test Mac")
        recorder.startDelay = .milliseconds(400)
        recorder.record(path: "Local.md", text: "# Local, saved\n")
        gate.open()
        #expect(await eventually { model.session?.vault.id == device.server })
        // Long enough for a write that the adoption did not wait for to land in the old folder.
        try await Task.sleep(for: .milliseconds(600))
        #expect(!FileManager.default.fileExists(atPath: old.path))
        let moved = VaultSupportFolders.history(applicationSupport: device.support.url, vaultID: device.server)
        let history = StoredVersionHistory(storage: FileVersionHistoryStorage(directory: moved), deviceName: "x")
        #expect(try await history.versions(of: "Local.md").count == 1)
        model.shutdown()
    }
}
