import Foundation
import SyncKit
import Testing
import VaultKit

@testable import SharedUI

/// The end of the time of a background refresh (`SyncService.interruptRun`) while a scene keeps the service attached.
@MainActor
@Suite struct SyncInterruptTests {
    @Test(.timeLimit(.minutes(1)))
    func anInterruptedRunStopsAlthoughTheServiceIsAttachedTwiceAndTheNextRunWorks() async throws {
        let rig = try await Rig()
        let backend = StallingBackend(base: rig.backend)
        var services = rig.services
        services.backend = backend
        let service = SyncService(vault: rig.vault, services: services)
        // The scene and the background session of the vault.
        service.attach()
        service.attach()
        #expect(await eventually { service.isRunning && backend.builds == 1 })

        service.interruptRun()
        #expect(!service.isRunning)
        #expect(service.nextRun == nil)
        // The background session lets go: the scene still holds the service, which keeps running.
        service.detach()
        #expect(service.started)

        // The run of the foreground starts and goes through (the cancelled one has let go of the state).
        await service.syncNow()
        #expect(service.failure == nil)
        #expect(service.indicator == .synced)
        #expect(service.runCount == 2)
        #expect(await rig.backend.server.text("A.md") == "# A\n")
        service.detach()
    }

    @Test func interruptingWithoutARunChangesNothing() async throws {
        let rig = try await Rig()
        let service = rig.service()
        service.start()
        #expect(await eventually { service.indicator == .synced })
        let runs = service.runCount
        service.interruptRun()
        #expect(service.indicator == .synced)
        #expect(service.runCount == runs)
        service.stop()
        // A stopped service stays stopped.
        service.interruptRun()
        #expect(!service.started)
    }
}

/// Holds the first build of an engine until the run is cancelled; later builds are immediate.
private final class StallingBackend: SyncBackend, @unchecked Sendable {
    private let base: MemorySyncBackend
    private let lock = NSLock()
    private var count = 0

    init(base: MemorySyncBackend) { self.base = base }

    var builds: Int { lock.withLock { count } }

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
            count += 1
            return count == 1
        }
        if first { try await Task.sleep(for: .seconds(60)) }
        return try await base.makeEngine(
            account: account, vault: vault, principal: principal, allowMassDeletion: allowMassDeletion,
            preparation: preparation)
    }
}
