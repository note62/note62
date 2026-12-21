import EditorKit
import Foundation
import Observation
import SyncKit
import Testing
import VaultKit

@testable import SharedUI

/// Short pauses, so that the tests wait for milliseconds, not seconds.
let fastSchedule = SyncSchedule(
    debounce: .milliseconds(60), maxDebounce: .milliseconds(300), interval: .seconds(30),
    backoffBase: .milliseconds(80), backoffMax: .milliseconds(320))

let testSecret = SyncSecret.webDAV(user: "tester", password: "correct-horse-battery")

/// A vault folder, a server in memory and the stores of one test.
@MainActor
struct Rig {
    let folder: TempFolder
    let vault: Vault
    let backend: MemorySyncBackend
    let stores = InMemorySyncStores()

    init(
        enabled: Bool = true, files: [String: String] = ["A.md": "# A\n"], listingIssues: [ListingIssue] = []
    ) async throws {
        folder = try TempFolder()
        for (path, text) in files { try folder.write(path, text) }
        vault = try Vault.open(at: folder.url)
        var memory = MemorySyncBackend()
        memory.listingIssues = listingIssues
        backend = memory
        var account = SyncAccount(kind: .webDAV, isEnabled: enabled, webDAVURL: "https://example.test/dav/")
        account = try await backend.probe(account, secret: testSecret)
        account.isEnabled = enabled
        try stores.save(account, vault: vault.id)
        try await stores.setSecret(testSecret, for: vault.id)
    }

    var services: SyncServices {
        SyncServices(
            accounts: stores, credentials: stores, backend: backend, keys: InMemoryVaultKeyStore(),
            schedule: fastSchedule)
    }

    func service() -> SyncService { SyncService(vault: vault, services: services) }
}

@MainActor
@Suite struct SyncServiceTests {
    @Test func aVaultWithoutSynchronizationDoesNothing() async throws {
        let rig = try await Rig(enabled: false)
        let service = rig.service()
        service.start()
        try await Task.sleep(for: .milliseconds(150))
        #expect(service.indicator == .off)
        #expect(service.runCount == 0)
        #expect(await rig.backend.server.paths().isEmpty)
        service.stop()
    }

    @Test func itRunsAtTheStartAndShowsSynchronized() async throws {
        let rig = try await Rig()
        let service = rig.service()
        // Before the first run ends the pill is "in progress", never "synchronized".
        #expect(service.indicator == .syncing)
        service.start()
        #expect(await eventually { service.indicator == .synced })
        #expect(await rig.backend.server.text("A.md") == "# A\n")
        // The device also registers itself in the lock journal (an empty acknowledgement): that is not a note.
        #expect(service.lastReport?.uploaded.filter { !$0.hasPrefix(".note62/") } == ["A.md"])
        #expect(service.lastRun != nil)
        #expect(service.failure == nil)
        service.stop()
    }

    @Test func changesInTheVaultAreSynchronizedOncePerBurst() async throws {
        let rig = try await Rig()
        let service = rig.service()
        service.start()
        #expect(await eventually { service.indicator == .synced })
        #expect(service.runCount == 1)
        try rig.folder.write("B.md", "# B\n")
        // The whole burst arrives in one main-actor turn, so no timer can fire between its changes. (Sleeping 20 ms
        // between them, under the 60 ms pause, let a loaded machine overrun the pause and start a run mid-burst.)
        for _ in 0..<4 { service.vaultDidChange([.changed("B.md")]) }
        // Nothing has run yet, and the four changes planned a single run.
        #expect(service.runCount == 1)
        #expect(await eventually { service.runCount == 2 && !service.isRunning })
        #expect(await rig.backend.server.text("B.md") == "# B\n")
        try await Task.sleep(for: .milliseconds(200))
        #expect(service.runCount == 2)
        service.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func aRunStartsEvenWhenTheChangesNeverPause() async throws {
        let rig = try await Rig()
        // The pause after a change is a minute, so only the maximum of 300 ms can start the run.
        var services = rig.services
        services.schedule = SyncSchedule(
            debounce: .seconds(60), maxDebounce: .milliseconds(300), interval: .seconds(30),
            backoffBase: .milliseconds(80), backoffMax: .milliseconds(320))
        let service = SyncService(vault: rig.vault, services: services)
        service.start()
        #expect(await eventually { service.indicator == .synced })
        let runsBefore = service.runCount
        try rig.folder.write("B.md", "# B\n")
        // Changes keep coming every 30 ms until the run has started (or all of them were sent).
        let total = 300
        let sent = MainActorCounter()
        let typing = Task { @MainActor in
            for _ in 0..<total where !Task.isCancelled {
                service.vaultDidChange([.changed("B.md")])
                sent.increment()
                try? await Task.sleep(for: .milliseconds(30))
            }
        }
        // Ends at the start of a run, or when all the changes were sent (then the test fails with a message).
        await waitUntil(
            watching: {
                _ = service.runCount; _ = sent.value
            },
            until: { service.runCount > runsBefore || sent.value == total })
        let sentWhenStarted = sent.value
        typing.cancel()
        #expect(service.runCount > runsBefore, "no run started although the maximum pause had long passed")
        // About 1.5 s of typing at most: the count of changes does not depend on how busy the machine is.
        #expect(sentWhenStarted < 50, "the run waited for \(sentWhenStarted) changes")
        service.stop()
    }

    @Test func theAppsOwnFilesDoNotStartARun() async throws {
        let rig = try await Rig()
        let service = rig.service()
        service.start()
        #expect(await eventually { service.indicator == .synced })
        service.vaultDidChange([.changed(".note62/workspace-1.json"), .changed(".trash/old.md")])
        try await Task.sleep(for: .milliseconds(200))
        #expect(service.runCount == 1)
        service.vaultDidChange([.rescan])
        #expect(await eventually { service.runCount == 2 })
        service.stop()
    }

    @Test func aFailureBacksOffWithGrowingPausesAndRecovers() async throws {
        let rig = try await Rig()
        rig.backend.adapterHooks.setFault { operation, _ in operation == "list" ? .networkBefore : nil }
        let service = rig.service()
        service.start()
        #expect(await eventually { service.indicator == .error })
        #expect(service.failure?.kind == .network)
        #expect(service.nextRun != nil)
        // The pause grows (80, 160, 320 ms, then the cap), so failures keep coming by themselves.
        #expect(await eventually { service.consecutiveFailures >= 3 })
        #expect(service.indicator == .error)
        rig.backend.adapterHooks.setFault(nil)
        #expect(await eventually { service.indicator == .synced })
        #expect(service.consecutiveFailures == 0)
        #expect(service.failure == nil)
        #expect(await rig.backend.server.text("A.md") == "# A\n")
        service.stop()
    }

    @Test func thePausesGrowUpToTheCap() {
        let schedule = SyncSchedule(backoffBase: .seconds(30), backoffMax: .seconds(900))
        #expect(schedule.backoff(afterFailures: 1) == .seconds(30))
        #expect(schedule.backoff(afterFailures: 2) == .seconds(60))
        #expect(schedule.backoff(afterFailures: 5) == .seconds(480))
        #expect(schedule.backoff(afterFailures: 6) == .seconds(900))
        #expect(schedule.backoff(afterFailures: 500) == .seconds(900))
    }

    @Test func changesDuringABackoffWaitForTheRetry() async throws {
        let rig = try await Rig()
        var slow = rig.services
        // The cap too: `backoffMax` (320 ms) would otherwise end the pause within the window the test watches.
        slow.schedule.backoffBase = .seconds(60)
        slow.schedule.backoffMax = .seconds(60)
        rig.backend.adapterHooks.setFault { _, _ in .networkBefore }
        let service = SyncService(vault: rig.vault, services: slow)
        service.start()
        #expect(await eventually { service.indicator == .error })
        let runs = service.runCount
        service.vaultDidChange([.changed("A.md")])
        try await Task.sleep(for: .milliseconds(200))
        #expect(service.runCount == runs)
        // "Synchronize now" does not wait for the pause.
        rig.backend.adapterHooks.setFault(nil)
        await service.syncNow()
        #expect(service.indicator == .synced)
        service.stop()
    }

    @Test func wrongCredentialsStopTheServiceUntilTheUserActs() async throws {
        let rig = try await Rig()
        try await rig.stores.removeSecret(for: rig.vault.id)
        let service = rig.service()
        service.start()
        #expect(await eventually { service.indicator == .error })
        #expect(service.failure?.kind == .unauthorized)
        #expect(service.nextRun == nil)
        let runs = service.runCount
        try await Task.sleep(for: .milliseconds(400))
        #expect(service.runCount == runs)
        // The user fixes the credentials and asks again.
        try await rig.stores.setSecret(testSecret, for: rig.vault.id)
        await service.syncNow()
        #expect(service.indicator == .synced)
        service.stop()
    }

    @Test func turningItOffStopsTheRunsAndTurningItOnStartsThem() async throws {
        let rig = try await Rig()
        let service = rig.service()
        service.start()
        #expect(await eventually { service.indicator == .synced })
        try await service.setEnabled(false)
        #expect(service.indicator == .off)
        #expect(service.lastRun == nil)
        try rig.folder.write("B.md", "# B\n")
        service.vaultDidChange([.changed("B.md")])
        await service.syncNow()
        try await Task.sleep(for: .milliseconds(250))
        #expect(await rig.backend.server.text("B.md") == nil)
        #expect(service.runCount == 1)
        // The account is stored as off: a new service starts as off.
        #expect(rig.stores.load(vault: rig.vault.id)?.isEnabled == false)
        try await service.setEnabled(true)
        #expect(await eventually { service.indicator == .synced })
        #expect(await rig.backend.server.text("B.md") == "# B\n")
        service.stop()
    }

    @Test func turningItOnNeedsATestedConnectionAndSecrets() async throws {
        let rig = try await Rig(enabled: false)
        try await rig.stores.removeSecret(for: rig.vault.id)
        let service = rig.service()
        service.start()
        await #expect(throws: SyncSetupError.missingCredentials) { try await service.setEnabled(true) }
        var untested = service.account
        untested.forgetProbe()
        try await service.save(untested, secret: testSecret)
        await #expect(throws: SyncSetupError.notTested) { try await service.setEnabled(true) }
        service.stop()
    }

    @Test func stoppingCancelsThePlannedRuns() async throws {
        let rig = try await Rig()
        let service = rig.service()
        service.start()
        #expect(await eventually { service.indicator == .synced })
        service.vaultDidChange([.changed("A.md")])
        service.stop()
        try await Task.sleep(for: .milliseconds(200))
        #expect(service.runCount == 1)
        #expect(service.nextRun == nil)
    }

    @Test func aNewRunWaitsUntilTheCancelledOneHasLetGo() async throws {
        let rig = try await Rig()
        let probe = ListProbe()
        rig.backend.adapterHooks.setInterleave { operation, _ in
            if operation == "list" { await probe.enter() }
        }
        let service = rig.service()
        service.start()
        #expect(await eventually { probe.calls == 1 })
        // The first run hangs in the engine and does not notice the cancellation yet; the vault is closed and
        // opened again (a new service) or the account is saved: no second engine may touch the same state.
        service.stop()
        let reopened = rig.service()
        reopened.start()
        try await Task.sleep(for: .milliseconds(200))
        #expect(probe.calls == 1)
        probe.release()
        #expect(await eventually { probe.calls == 2 && reopened.indicator == .synced })
        #expect(probe.maxInFlight == 1)
        reopened.stop()
    }

    @Test func aFileThatFailsIsNotReportedAsSynchronized() async throws {
        let rig = try await Rig(files: ["A.md": "# A\n", "Bad.md": "# Bad\n"])
        // The local file cannot be read: the run goes on with the rest and records the file as failed.
        let bad = rig.folder.url.appendingPathComponent("Bad.md").path
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: bad)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: bad) }
        let service = rig.service()
        service.start()
        #expect(await eventually { service.lastRun != nil && !service.isRunning })
        #expect(service.indicator == .error)
        #expect(service.failedFiles.map(\.path) == ["Bad.md"])
        // A later run that transfers nothing must not hide the report with the failure.
        await service.syncNow()
        #expect(service.indicator == .error)
        #expect(service.lastReport?.failed.map(\.path) == ["Bad.md"])
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: bad)
        await service.syncNow()
        #expect(service.indicator == .synced)
        #expect(service.failedFiles.isEmpty)
        service.stop()
    }

    @Test func newSecretsReplaceTheOldOnlyAfterTheRunOfTheOldServerHasEnded() async throws {
        let rig = try await Rig()
        let probe = ListProbe()
        rig.backend.adapterHooks.setInterleave { operation, _ in
            if operation == "list" { await probe.enter() }
        }
        let service = rig.service()
        service.start()
        #expect(await eventually { probe.calls == 1 })
        let replacement = SyncSecret.webDAV(user: "other", password: "password-of-another-server")
        let account = service.account
        let saving = Task { @MainActor in try await service.save(account, secret: replacement) }
        try await Task.sleep(for: .milliseconds(200))
        // The run still hangs in a request to the old server: it must not see the new password.
        #expect(try await rig.stores.secret(for: rig.vault.id) == testSecret)
        probe.release()
        try await saving.value
        #expect(try await rig.stores.secret(for: rig.vault.id) == replacement)
        service.stop()
    }

    @Test func conflictsAreCountedForThePill() async throws {
        let rig = try await Rig(files: ["A.md": "one\n"])
        let service = rig.service()
        service.start()
        #expect(await eventually { service.indicator == .synced })
        try rig.folder.write("A.md", "local\n")
        _ = await rig.backend.server.put("A.md", "remote\n")
        await service.syncNow()
        #expect(service.openConflicts == 1)
        #expect(service.indicator == .conflicts)
        #expect(service.lastReport?.conflicts.count == 1)
        service.stop()
    }

    @Test func aConflictResolvedByDeletingAFileIsNoLongerOpen() async throws {
        let rig = try await Rig(files: ["A.md": "one\n"])
        let service = rig.service()
        service.start()
        #expect(await eventually { service.indicator == .synced })
        try rig.folder.write("A.md", "local\n")
        _ = await rig.backend.server.put("A.md", "remote\n")
        await service.syncNow()
        #expect(service.indicator == .conflicts)
        // The user deletes the copy, as the popover says.
        let copy = try #require(service.lastReport?.conflicts.first?.copyPath)
        try FileManager.default.removeItem(at: rig.folder.url.appendingPathComponent(copy))
        await service.syncNow()
        #expect(service.openConflicts == 0)
        #expect(service.indicator == .synced)
        // It stays closed after a restart of the service.
        let again = rig.service()
        again.start()
        #expect(await eventually { again.indicator == .synced })
        #expect(again.openConflicts == 0)
        service.stop()
        again.stop()
    }

    @Test func aLockedNoteTravelsOnlyAsItsEncryptedFile() async throws {
        let rig = try await Rig(files: [:])
        let sealed: [UInt8] = [0x4e, 0x36, 0x32, 0x4c, 0x00, 0xff, 0x10, 0x80, 0x7f]
        try rig.folder.writeBytes("Secret.md.n62lock", sealed)
        let service = rig.service()
        service.start()
        #expect(await eventually { service.indicator == .synced })
        #expect(await rig.backend.server.paths().filter { !$0.hasPrefix(".note62/") } == ["Secret.md.n62lock"])
        #expect(await rig.backend.server.data("Secret.md.n62lock") == Data(sealed))
        service.stop()
    }

    // MARK: The open note

    @Test func anOpenNoteWithoutUnsavedChangesShowsTheDownloadedText() async throws {
        let rig = try await Rig()
        let session = VaultSession(
            vault: rig.vault, watcherBackend: .polling(interval: 0.05), autosaveDelay: .milliseconds(60),
            sync: rig.services)
        await session.start()
        defer { session.stop() }
        let service = try #require(session.sync)
        #expect(await eventually { service.indicator == .synced })
        let (note, buffer) = try #require(await openAndAttach(session, "A.md"))
        _ = await rig.backend.server.put("A.md", "# A\nfrom another device\n")
        await service.syncNow()
        #expect(await eventually { buffer.text == withID("# A\nfrom another device\n") })
        #expect(note.conflict == nil)
    }

    @Test func anOpenNoteWithUnsavedChangesIsNotOverwrittenBehindTheEditor() async throws {
        let rig = try await Rig()
        let session = VaultSession(
            vault: rig.vault, watcherBackend: .polling(interval: 0.05), autosaveDelay: .seconds(60), sync: rig.services)
        await session.start()
        defer { session.stop() }
        let service = try #require(session.sync)
        #expect(await eventually { service.indicator == .synced })
        let (note, buffer) = try #require(await openAndAttach(session, "A.md"))
        buffer.type("typed, not saved yet", in: note)
        _ = await rig.backend.server.put("A.md", "# A\nfrom another device\n")
        await service.syncNow()
        // The file on disk is the downloaded one; the editor keeps what was typed and asks the user.
        #expect(await eventually { note.conflict != nil })
        #expect(buffer.text == withID("# A\ntyped, not saved yet"))
        #expect(note.isDirty)
        note.resolveConflict(.useDisk)
        #expect(buffer.text == withID("# A\nfrom another device\n"))
    }

    @Test func theSessionStopsTheServiceWithTheVault() async throws {
        let rig = try await Rig()
        let session = VaultSession(vault: rig.vault, watcherBackend: .polling(interval: 0.05), sync: rig.services)
        await session.start()
        let service = try #require(session.sync)
        #expect(await eventually { service.indicator == .synced })
        session.stop()
        try rig.folder.write("B.md", "# B\n")
        try await Task.sleep(for: .milliseconds(250))
        #expect(service.runCount == 1)
    }

    @Test func windowsOfOneVaultShareTheServiceAndItStopsWithTheLastOne() async throws {
        let rig = try await Rig()
        let first = VaultSession(vault: rig.vault, watcherBackend: .polling(interval: 0.05), sync: rig.services)
        let second = VaultSession(vault: rig.vault, watcherBackend: .polling(interval: 0.05), sync: rig.services)
        await first.start()
        await second.start()
        let service = try #require(first.sync)
        #expect(second.sync === service)
        #expect(await eventually { service.indicator == .synced })
        // Closing one window does not stop the other one.
        first.stop()
        service.vaultDidChange([.rescan])
        #expect(await eventually { service.runCount == 2 })
        // Turning it off in a window turns it off for all of them.
        try await second.sync?.setEnabled(false)
        #expect(service.indicator == .off)
        try await service.setEnabled(true)
        second.stop()
        let runs = service.runCount
        service.vaultDidChange([.rescan])
        try await Task.sleep(for: .milliseconds(250))
        #expect(service.runCount == runs)
    }

    @MainActor
    private func openAndAttach(_ session: VaultSession, _ path: String) async -> (OpenNote, FakeBuffer)? {
        session.select(path)
        guard await eventually({ session.openNote?.path == path }), let note = session.openNote else { return nil }
        let buffer = FakeBuffer()
        note.editor.attach(buffer)
        return (note, buffer)
    }
}

@Suite struct SyncFailureTests {
    @Test func mapsTheErrorsOfTheEngine() {
        #expect(SyncFailure(SyncAdapterError.unauthorized).kind == .unauthorized)
        #expect(SyncFailure(SyncAdapterError.unauthorized).retriesAutomatically == false)
        #expect(SyncFailure(SyncAdapterError.network("timeout")).kind == .network)
        #expect(SyncFailure(SyncAdapterError.network("timeout")).retriesAutomatically)
        #expect(SyncFailure(SyncAdapterError.server("HTTP 503")).detail == "HTTP 503")
        #expect(SyncFailure(SyncError.suspiciousRemoteDeletion(missing: 12, known: 20)).kind == .suspiciousDeletion)
        #expect(SyncFailure(SyncError.suspiciousLocalDeletion(missing: 12, known: 20)).retriesAutomatically == false)
        #expect(SyncFailure(SyncSetupError.notTested).kind == .notConfigured)
    }

    @Test func secretsAreNeverPrinted() {
        let text = "\(testSecret) \(String(reflecting: testSecret))"
        #expect(!text.contains("correct-horse-battery"))
        #expect(!text.contains("tester"))
    }
}

/// Holds the first `list` of the engine until released (and ignores the cancellation, like a request that is
/// already on the wire), and counts how many are inside at once.
final class ListProbe: @unchecked Sendable {
    private let lock = NSLock()
    private var held: [CheckedContinuation<Void, Never>] = []
    private var released = false
    private var total = 0
    private var inFlight = 0
    private var peak = 0

    var calls: Int { lock.withLock { total } }
    var maxInFlight: Int { lock.withLock { peak } }

    func enter() async {
        let first = lock.withLock { () -> Bool in
            total += 1
            inFlight += 1
            peak = max(peak, inFlight)
            return total == 1
        }
        if first {
            await withCheckedContinuation { continuation in
                let resume = lock.withLock { () -> Bool in
                    if released { return true }
                    held.append(continuation)
                    return false
                }
                if resume { continuation.resume() }
            }
        }
        lock.withLock { inFlight -= 1 }
    }

    func release() {
        let waiting = lock.withLock { () -> [CheckedContinuation<Void, Never>] in
            released = true
            defer { held = [] }
            return held
        }
        for continuation in waiting { continuation.resume() }
    }
}

/// A counter for the main actor (the typing task of a test).
@MainActor @Observable
private final class MainActorCounter {
    private(set) var value = 0
    func increment() { value += 1 }
}
