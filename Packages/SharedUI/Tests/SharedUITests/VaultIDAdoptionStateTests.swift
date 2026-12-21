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
