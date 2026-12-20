import SyncKit
import Testing
import VaultKit

@testable import SharedUI

/// "Synchronize now" while another run is going: it must return only when a run has really ended (#965).
@MainActor
@Suite struct SyncNowRaceTests {
    @Test func syncNowWaitsForTheRunThatReplacesOneCancelledByTheSaveOfTheAccount() async throws {
        let rig = try await Rig()
        let probe = ListProbe()
        rig.backend.adapterHooks.setInterleave { operation, _ in
            if operation == "list" { await probe.enter() }
        }
        let service = rig.service()
        service.start()
        #expect(await eventually { probe.calls == 1 })
        let waiting = Task { @MainActor in await service.syncNow() }
        // The account is saved while the run hangs in the request: the run is cancelled and a new one follows.
        let account = service.account
        let saving = Task { @MainActor in try await service.save(account, secret: testSecret) }
        #expect(await eventually { service.reconfiguring > 0 })
        probe.release()
        await waiting.value
        // Nothing but a run that has ended may let "Synchronize now" return: not the cancelled one.
        #expect(service.lastCompletedRun > 0)
        #expect(await rig.backend.server.text("A.md") == "# A\n")
        try await saving.value
        service.stop()
    }

    @Test func syncNowDoesNotRestartARunThatABackgroundRefreshInterrupted() async throws {
        let rig = try await Rig()
        let probe = ListProbe()
        rig.backend.adapterHooks.setInterleave { operation, _ in
            if operation == "list" { await probe.enter() }
        }
        let service = rig.service()
        service.start()
        #expect(await eventually { probe.calls == 1 })
        let waiting = Task { @MainActor in await service.syncNow() }
        await Task.yield()
        // The time of the background refresh is up: the run is cancelled and nothing replaces it.
        service.interruptRun()
        probe.release()
        await waiting.value
        #expect(service.runCount == 1)
        #expect(!service.isRunning)
        service.stop()
    }
}
