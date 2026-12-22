import Foundation
import SwiftUI
import Testing
import VaultKit

@testable import SharedUI

/// What happens when the app leaves the foreground (`BackgroundSync`), without the system's background task.
@MainActor
@Suite struct BackgroundSyncTests {
    /// Only the background work starts runs: the debounce and the periodic run are hours away.
    private func services(_ rig: Rig, backend: (any SyncBackend)? = nil) -> SyncServices {
        var services = rig.services
        if let backend { services.backend = backend }
        services.schedule = SyncSchedule(
            debounce: .seconds(3600), maxDebounce: .seconds(3600), interval: .seconds(3600))
        return services
    }

    private func synced(_ rig: Rig) async -> SyncService {
        let service = SyncService(vault: rig.vault, services: services(rig))
        service.attach()
        #expect(await eventually { service.indicator == .synced })
        return service
    }

    /// A window whose open note is written when asked; the watcher reports the change a moment later.
    private func window(_ rig: Rig, _ service: SyncService, writes text: String? = nil) -> BackgroundSceneVault {
        BackgroundSceneVault(
            save: {
                guard let text else { return }
                try? rig.folder.write("A.md", text)
                Task {
                    try? await Task.sleep(for: .milliseconds(20))
                    service.vaultDidChange([.changed("A.md")])
                }
            },
            sync: { service })
    }

    @Test(.timeLimit(.minutes(1)))
    func theWrittenNoteIsSentAndTheTaskEnds() async throws {
        let rig = try await Rig()
        let service = await synced(rig)
        let time = FakeBackgroundTime()
        let background = BackgroundSync(time: time, settle: .milliseconds(300))

        background.windowChanged(UUID(), phase: .background, vault: window(rig, service, writes: "# B\n"))
        #expect(time.begun == 1)
        #expect(await eventually { time.ended == 1 })
        #expect(service.runCount == 2)
        #expect(await rig.backend.server.text("A.md") == "# B\n")
        service.detach()
        #expect(!service.started)
    }

    @Test(.timeLimit(.minutes(1)))
    func nothingToSendRunsNothing() async throws {
        let rig = try await Rig()
        let service = await synced(rig)
        let time = FakeBackgroundTime()
        let background = BackgroundSync(time: time, settle: .milliseconds(20))

        background.windowChanged(UUID(), phase: .background, vault: window(rig, service))
        #expect(await eventually { time.ended == 1 })
        #expect(service.runCount == 1)
        service.detach()
    }

    @Test func synchronizationTurnedOffAsksForNoTime() async throws {
        let rig = try await Rig(enabled: false)
        let service = SyncService(vault: rig.vault, services: services(rig))
        service.attach()
        let time = FakeBackgroundTime()
        let background = BackgroundSync(time: time, settle: .zero)
        var saved = 0

        background.windowChanged(
            UUID(), phase: .background, vault: BackgroundSceneVault(save: { saved += 1 }, sync: { service }))
        #expect(saved == 1)
        #expect(time.begun == 0)
        #expect(background.work == nil)
        service.detach()
    }

    @Test(.timeLimit(.minutes(1)))
    func theExpiredTimeInterruptsTheRunAndTheNextOneSendsTheChange() async throws {
        let rig = try await Rig()
        // The first run fails, the second (the one of the background) stalls.
        let backend = StallingBackend(base: rig.backend, failsFirst: true)
        let service = SyncService(vault: rig.vault, services: services(rig, backend: backend))
        service.attach()
        #expect(await eventually { service.failure != nil && !service.isRunning })
        let time = FakeBackgroundTime()
        let background = BackgroundSync(time: time, settle: .milliseconds(20))

        background.windowChanged(UUID(), phase: .background, vault: window(rig, service, writes: "# B\n"))
        #expect(await eventually { service.isRunning && backend.builds == 2 })
        time.expire()
        #expect(!service.isRunning)
        #expect(service.unsentChanges)
        #expect(time.ended == 1)

        await service.syncNow()
        #expect(service.failure == nil)
        #expect(await rig.backend.server.text("A.md") == "# B\n")
        #expect(await rig.backend.server.paths() == ["A.md"])
        service.detach()
    }

    @Test(.timeLimit(.minutes(1)))
    func oneWindowLeftWhileAnotherIsActiveDoesNotTouchTheSynchronization() async throws {
        let rig = try await Rig()
        let service = await synced(rig)
        let time = FakeBackgroundTime()
        let background = BackgroundSync(time: time, settle: .seconds(30))
        let (first, second) = (UUID(), UUID())
        let vault = window(rig, service)

        background.windowChanged(first, phase: .active, vault: vault)
        background.windowChanged(second, phase: .active, vault: vault)
        background.windowChanged(first, phase: .background, vault: vault)
        #expect(time.begun == 0)
        background.windowChanged(second, phase: .background, vault: vault)
        #expect(time.begun == 1)
        // A window comes back: the task ends, the service keeps running.
        background.windowChanged(first, phase: .inactive, vault: vault)
        #expect(time.ended == 1)
        #expect(background.work == nil)
        #expect(service.started)
        // Closing the only window in the foreground leaves all the rest in the background.
        background.windowClosed(first)
        #expect(time.begun == 2)
        service.detach()
        #expect(service.started)
        background.windowChanged(second, phase: .active, vault: vault)
        #expect(!service.started)
    }
}

@MainActor
private final class FakeBackgroundTime: BackgroundTime {
    private(set) var begun = 0
    private(set) var ended = 0
    private var expired: (@MainActor () -> Void)?

    func begin(expired: @escaping @MainActor () -> Void) -> Int? {
        begun += 1
        self.expired = expired
        return begun
    }

    func end(_ task: Int) { ended += 1 }

    func expire() { expired?() }
}
