import SyncKit
import Testing
import VaultKit

@testable import SharedUI

@MainActor
@Suite struct SyncEnableControlsTests {
    private func controls(
        running: Bool = false, canTest: Bool = true, changes: Bool = false, saved: Bool = false
    ) -> SyncEnableControls {
        SyncEnableControls(isRunning: running, canTest: canTest, hasChanges: changes, hasSavedSetup: saved)
    }

    @Test func aFreshFormStartsAndNeedsATestableForm() {
        let ready = controls()
        #expect(ready.action == .start)
        #expect(ready.isActionEnabled)
        #expect(ready.showsFirstRunNote)
        #expect(!ready.showsStatus && !ready.showsApply)
        #expect(!controls(canTest: false).isActionEnabled)
    }

    @Test func aRunningSynchronizationPausesAndShowsItsStatus() {
        let running = controls(running: true, canTest: false, saved: true)
        #expect(running.action == .pause)
        #expect(running.isActionEnabled)
        #expect(running.showsStatus)
        #expect(!running.showsFirstRunNote)
        #expect(!running.showsApply)
    }

    @Test func applyAppearsOnlyForAChangedFormWhileRunning() {
        #expect(controls(running: true, changes: true).showsApply)
        #expect(!controls(running: true).showsApply)
        #expect(!controls(changes: true).showsApply)
        #expect(!controls(changes: true, saved: true).showsApply)
    }

    @Test func aPausedVaultWithStoredSettingsResumes() {
        let paused = controls(saved: true)
        #expect(paused.action == .resume)
        #expect(paused.isActionEnabled)
        #expect(!paused.showsFirstRunNote)
        #expect(!paused.showsStatus)
        #expect(!controls(canTest: false, saved: true).isActionEnabled)
    }

    @Test func aChangedFormOfAPausedVaultStartsAgainWithATest() {
        let edited = controls(changes: true, saved: true)
        #expect(edited.action == .start)
        #expect(edited.showsFirstRunNote)
    }

    @Test func theButtonFollowsTheLifeOfTheSynchronization() async throws {
        let folder = try TempFolder()
        let support = try TempFolder()
        try folder.write("A.md", "# A\n")
        let stores = InMemorySyncStores()
        let service = SyncService(
            vault: try Vault.open(at: folder.url),
            services: SyncServices(
                accounts: FileSyncAccountStore(applicationSupport: support.url), credentials: stores,
                backend: MemorySyncBackend(), keys: InMemoryVaultKeyStore(),
                schedule: SyncSchedule(debounce: .milliseconds(60), interval: .seconds(30))))
        let model = SyncSettingsModel(service: service)
        await model.load()
        #expect(SyncEnableControls(model: model).action == .start)
        #expect(!SyncEnableControls(model: model).isActionEnabled)

        model.webDAVURL = "https://example.test/dav/"
        model.user = "tester"
        model.password = "pw"
        let start = SyncEnableControls(model: model)
        #expect(start.action == .start)
        #expect(start.isActionEnabled)
        await start.perform(on: model)
        #expect(service.isEnabled)
        #expect(SyncEnableControls(model: model).action == .pause)

        await SyncEnableControls(model: model).perform(on: model)
        #expect(!service.isEnabled)
        let paused = SyncEnableControls(model: model)
        #expect(paused.action == .resume)
        #expect(paused.isActionEnabled)

        await paused.perform(on: model)
        #expect(service.isEnabled)
        #expect(SyncEnableControls(model: model).action == .pause)
        service.stop()
    }
}
