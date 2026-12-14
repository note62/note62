import Foundation
import SyncKit
import Testing

@testable import SharedUI

/// `synchronizeBeforeConnecting()` may say `.ready` only when a run that started after the request has ended.
/// One test per reason that `syncNow()` can end without such a run.
@MainActor
@Suite struct SyncReadinessRunTests {
    private func runningService(_ rig: Rig) async -> SyncService {
        let service = rig.service()
        service.start()
        _ = await eventually { service.indicator == .synced }
        return service
    }

    @Test func aRunThatEndedAfterTheRequestMakesItReady() async throws {
        let rig = try await Rig()
        let service = await runningService(rig)
        let before = service.lastCompletedRun
        #expect(await service.synchronizeBeforeConnecting() == .ready)
        #expect(service.lastCompletedRun > before)
        service.stop()
    }

    @Test func aRunDeferredForTheConflictWindowIsNotReady() async throws {
        let rig = try await Rig()
        let service = await runningService(rig)
        let runs = service.runCount
        service.conflictQueue.actions = 1
        #expect(await service.synchronizeBeforeConnecting() == .notRun)
        #expect(service.conflictQueue.runDeferred)
        #expect(service.runCount == runs)
        service.conflictQueue.actions = 0
        service.stop()
    }

    @Test func aServiceBeingSetUpAgainIsNotReady() async throws {
        let rig = try await Rig()
        let service = await runningService(rig)
        service.reconfiguring = 1
        #expect(await service.synchronizeBeforeConnecting() == .notRun)
        service.reconfiguring = 0
        service.stop()
    }

    @Test func secretsThatMayNotBelongToTheAccountAreNotReady() async throws {
        let rig = try await Rig()
        let service = await runningService(rig)
        service.secretsUntrusted = true
        #expect(await service.synchronizeBeforeConnecting() == .notRun)
        service.secretsUntrusted = false
        service.stop()
    }

    @Test func aServiceThatIsNotStartedOrSwitchedOffHasNothingToWaitFor() async throws {
        let rig = try await Rig()
        let stopped = rig.service()
        #expect(await stopped.synchronizeBeforeConnecting() == .ready)
        #expect(stopped.runCount == 0)
        let off = try await Rig(enabled: false)
        let disabled = off.service()
        disabled.start()
        #expect(await disabled.synchronizeBeforeConnecting() == .ready)
        #expect(disabled.runCount == 0)
        disabled.stop()
    }

    @Test func aRunThatFailsIsFailedNotReady() async throws {
        let rig = try await Rig()
        let service = await runningService(rig)
        rig.backend.adapterHooks.setFault { operation, _ in operation == "list" ? .networkBefore : nil }
        #expect(await service.synchronizeBeforeConnecting() == .failed)
        service.stop()
    }

    @Test func missingSecretsOfALockedVaultAreFailedNotReady() async throws {
        let rig = try await Rig()
        try await rig.stores.removeSecret(for: rig.vault.id)
        let service = rig.service()
        service.start()
        #expect(await service.synchronizeBeforeConnecting() == .failed)
        service.stop()
    }

    @Test func theRunThatWasGoingAtTheRequestDoesNotCount() async throws {
        let rig = try await Rig()
        let probe = ListProbe()
        rig.backend.adapterHooks.setInterleave { operation, _ in
            if operation == "list" { await probe.enter() }
        }
        let service = rig.service()
        service.start()
        #expect(await eventually { probe.calls == 1 })
        let request = Task { await service.synchronizeBeforeConnecting() }
        probe.release()
        #expect(await request.value == .ready)
        // The first run began before the request; only the second one proves anything.
        #expect(service.lastCompletedRun == 2)
        service.stop()
    }

    @Test func aRunThatIsCancelledByStoppingTheServiceIsNotReady() async throws {
        let rig = try await Rig()
        let probe = ListProbe()
        rig.backend.adapterHooks.setInterleave { operation, _ in
            if operation == "list" { await probe.enter() }
        }
        let service = rig.service()
        service.start()
        #expect(await eventually { probe.calls == 1 })
        let request = Task { await service.synchronizeBeforeConnecting() }
        await Task.yield()
        service.stop()
        probe.release()
        #expect(await request.value == .notRun)
        #expect(service.lastCompletedRun == 0)
    }

    @Test func notRunIsNeverAllowed() {
        #expect(!SyncReadiness.notRun.allows(note: nil))
        #expect(SyncReadiness.notRun.unsynchronized.isEmpty)
    }
}
