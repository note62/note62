import Foundation
import SyncKit
import Testing
import VaultKit

@testable import SharedUI

/// The actions of the conflict window and the runs of synchronization never overlap (docs/06).
@MainActor
@Suite struct SyncServiceConflictTests {
    @Test func aStoppedServiceGivesNoEngine() async throws {
        let rig = try await Rig()
        let service = rig.service()
        await #expect(throws: SyncSetupError.missingCredentials) {
            try await service.withConflictEngine { _ in 1 }
        }
    }

    @Test func aServiceWithSynchronizationOffGivesNoEngine() async throws {
        let rig = try await Rig(enabled: false)
        let service = rig.service()
        service.start()
        await #expect(throws: SyncSetupError.missingCredentials) {
            try await service.withConflictEngine { _ in 1 }
        }
        service.stop()
    }

    @Test func secretsThatMayNotBelongToTheAccountGiveNoEngine() async throws {
        let rig = try await Rig()
        let service = rig.service()
        service.start()
        await service.syncNow()
        service.secretsUntrusted = true
        await #expect(throws: SyncSetupError.missingCredentials) {
            try await service.withConflictEngine { _ in 1 }
        }
        service.stop()
    }

    @Test func anAccountThatIsBeingReplacedAsksTheWindowToWait() async throws {
        let rig = try await Rig()
        let service = rig.service()
        service.start()
        await service.syncNow()
        service.reconfiguring = 1
        await #expect(throws: ConflictError.busy) {
            try await service.withConflictEngine { _ in 1 }
        }
        service.reconfiguring = 0
        service.stop()
    }

    @Test func theEngineIsTheOneOfTheRunsAndNeverTwoAreMade() async throws {
        let rig = try await Rig()
        let service = rig.service()
        service.start()
        await service.syncNow()
        let first = try await service.withConflictEngine { ObjectIdentifier($0) }
        let second = try await service.withConflictEngine { ObjectIdentifier($0) }
        #expect(first == second)
        service.stop()
    }

    @Test func anActionAtTheStartWaitsForTheRunAndTheRunIsNotAnError() async throws {
        let rig = try await Rig()
        let service = rig.service()
        service.start()  // the first run is going
        let count = try await service.withConflictEngine { try await $0.conflicts(includeResolved: true).count }
        #expect(count == 0)
        #expect(!service.isRunning)
        try await Task.sleep(for: .milliseconds(150))
        #expect(service.failure == nil)
        service.stop()
    }

    @Test func aRunAskedForDuringAnActionWaitsAndFailsNothing() async throws {
        let rig = try await Rig()
        let service = rig.service()
        service.start()
        await service.syncNow()
        let before = service.runCount
        let asked = Box<Task<Void, Never>?>(nil)
        _ = try await service.withConflictEngine { engine in
            await MainActor.run { asked.value = Task { await service.syncNow() } }
            try await Task.sleep(for: .milliseconds(150))
            return try await engine.conflicts().count
        }
        await asked.value?.value
        // The run that was asked for starts when the action has ended.
        #expect(await eventually { service.runCount == before + 1 && !service.isRunning })
        #expect(service.failure == nil)
        service.stop()
    }

    @Test func actionsGoOneAfterAnother() async throws {
        let rig = try await Rig()
        let service = rig.service()
        service.start()
        await service.syncNow()
        let log = Box<[String]>([])
        let gate = Gate()
        async let first: Void = service.withConflictEngine { _ in
            log.value.append("first begins")
            await gate.wait()
            log.value.append("first ends")
        }
        #expect(await eventually { log.value == ["first begins"] })
        async let second: Void = service.withConflictEngine { _ in log.value.append("second begins") }
        #expect(await eventually { service.conflictQueue.actions == 2 })
        gate.open()
        _ = try await (first, second)
        #expect(log.value == ["first begins", "first ends", "second begins"])
        service.stop()
    }

    @Test func replacingTheAccountWaitsForTheAction() async throws {
        let rig = try await Rig()
        let service = rig.service()
        service.start()
        await service.syncNow()
        let log = Box<[String]>([])
        let gate = Gate()
        async let action: Void = service.withConflictEngine { _ in
            log.value.append("begins")
            await gate.wait()
            log.value.append("ends")
        }
        #expect(await eventually { log.value == ["begins"] })
        async let replaced: Void = service.setEnabled(false)
        // The account is being replaced (quiesce) and waits for the action.
        #expect(await eventually { service.reconfiguring > 0 })
        gate.open()
        try await action
        try await replaced
        log.value.append("account replaced")
        #expect(log.value == ["begins", "ends", "account replaced"])
        service.stop()
    }

    @Test func severalActionsAndRequestedRunsStartTheRunExactlyOnce() async throws {
        let rig = try await Rig()
        let service = rig.service()
        service.start()
        await service.syncNow()
        let before = service.runCount
        let gate = Gate()
        async let first: Void = service.withConflictEngine { _ in await gate.wait() }
        async let second: Void = service.withConflictEngine { _ in await gate.wait() }
        async let third: Void = service.withConflictEngine { _ in await gate.wait() }
        #expect(await eventually { service.conflictQueue.actions == 3 })
        for _ in 0..<3 { await service.syncNow() }
        gate.open()
        _ = try await (first, second, third)
        #expect(await eventually { service.runCount == before + 1 && !service.isRunning })
        try await Task.sleep(for: .milliseconds(150))
        #expect(service.runCount == before + 1)
        service.stop()
    }

    @Test func theConfirmationOfADeletionSurvivesTheDeferral() async throws {
        let rig = try await Rig()
        let backend = ConfirmationBackend(rig.backend)
        let service = SyncService(
            vault: rig.vault,
            services: SyncServices(
                accounts: rig.stores, credentials: rig.stores, backend: backend, keys: InMemoryVaultKeyStore(),
                schedule: fastSchedule))
        service.start()
        await service.syncNow()
        #expect(backend.confirmations == [false])
        let gate = Gate()
        async let action: Void = service.withConflictEngine { _ in await gate.wait() }
        #expect(await eventually { service.conflictQueue.isRunning })
        await service.syncNow(allowMassDeletion: true)
        await service.syncNow()
        gate.open()
        try await action
        #expect(await eventually { backend.confirmations == [false, true] && !service.isRunning })
        service.stop()
    }
}

@MainActor
@Suite struct ConflictWindowLockTests {
    @Test func theWindowIsToldWhenTheVaultIsLockedAndUnlocked() async throws {
        let folder = try lockNotesFolder()
        let session = try await makeLockSession(folder, services: lockServices())
        defer { session.stop() }
        _ = try await session.locks.setUp(password: "pw", withRecovery: false)
        let told = Box(0)
        VaultSession.followLock(of: session.locks, isAlive: { true }, react: { told.value += 1 })
        session.locks.lock()
        #expect(await eventually { told.value == 1 })
        try await session.locks.unlock(password: "pw")
        #expect(await eventually { told.value == 2 })
        // It stops when the model is gone.
        let alive = Box(true)
        let gone = Box(0)
        VaultSession.followLock(of: session.locks, isAlive: { alive.value }, react: { gone.value += 1 })
        alive.value = false
        session.locks.lock()
        try await Task.sleep(for: .milliseconds(100))
        #expect(gone.value == 0)
    }

    @Test func aLockDuringTheReactionIsNotMissed() async throws {
        let folder = try lockNotesFolder()
        let session = try await makeLockSession(folder, services: lockServices())
        defer { session.stop() }
        _ = try await session.locks.setUp(password: "pw", withRecovery: false)
        let gate = Gate()
        let told = Box(0)
        VaultSession.followLock(
            of: session.locks, isAlive: { true },
            react: {
                told.value += 1
                await gate.wait()  // the reaction is busy (a preview is being loaded) ...
            })
        session.locks.lock()
        #expect(await eventually { gate.isWaiting })
        // ... when the vault is unlocked and locked again: both are noticed.
        try await session.locks.unlock(password: "pw")
        #expect(await eventually { told.value == 2 })
        gate.open()
    }
}

@MainActor
@Suite struct ConflictWindowEditorTests {
    @Test func aNoteClosedWithAFailedWriteStillCountsAsUnsavedForTheWindow() async throws {
        let folder = try TempFolder()
        try folder.write("Sub/A.md", "# A\n")
        try folder.write("B.md", "# B\n")
        let vault = try Vault.open(at: folder.url)
        let session = VaultSession(
            vault: vault, watcherBackend: .polling(interval: 0.1), autosaveDelay: .milliseconds(60))
        await session.start()
        defer { session.stop() }
        session.select("Sub/A.md")
        #expect(await eventually { session.openNote?.path == "Sub/A.md" })
        let note = try #require(session.openNote)
        let buffer = FakeBuffer()
        note.editor.attach(buffer)
        // A file where the folder was makes the write fail; the note is left with its text unsaved.
        try folder.remove("Sub")
        try folder.write("Sub", "in the way")
        buffer.type(" edited", in: note)
        session.select("B.md")
        #expect(await eventually { session.openNote?.path == "B.md" })
        #expect(session.unsavedClosedNotes.count == 1)
        let environment = session.conflictEnvironment()
        // The window sees the kept editor: the note is not "closed", and it cannot be saved yet.
        #expect(environment.noteState("Sub/A.md") == .dirty)
        #expect(await environment.saveNote("Sub/A.md") == false)
        #expect(environment.noteState("B.md") == .clean)
        #expect(environment.noteState("Other.md") == .closed)
        // The disk is fine again: the save works, and the window may go on.
        try folder.remove("Sub")
        try folder.write("Sub/A.md", "# A\n")
        #expect(await environment.saveNote("Sub/A.md") == true)
        #expect(environment.noteState("Sub/A.md") != .dirty)
    }

    /// Codex finding (PR 206): the same vault open in two windows has two sessions; the conflict window of one must
    /// see the editor that the other keeps after a failed write.
    @Test func aNoteKeptUnsavedByAnotherWindowOfTheVaultCountsForTheWindow() async throws {
        let folder = try TempFolder()
        try folder.write("Sub/A.md", "# A\n")
        try folder.write("B.md", "# B\n")
        let first = VaultSession(
            vault: try Vault.open(at: folder.url), watcherBackend: .polling(interval: 0.1),
            autosaveDelay: .milliseconds(60))
        let second = VaultSession(
            vault: try Vault.open(at: folder.url), watcherBackend: .polling(interval: 0.1),
            autosaveDelay: .milliseconds(60))
        await first.start()
        await second.start()
        defer {
            first.stop()
            second.stop()
        }
        first.select("Sub/A.md")
        #expect(await eventually { first.openNote?.path == "Sub/A.md" })
        let note = try #require(first.openNote)
        let buffer = FakeBuffer()
        note.editor.attach(buffer)
        try folder.remove("Sub")
        try folder.write("Sub", "in the way")
        buffer.type(" edited", in: note)
        first.select("B.md")
        #expect(await eventually { first.openNote?.path == "B.md" })
        #expect(first.unsavedClosedNotes.count == 1)
        let environment = second.conflictEnvironment()
        #expect(environment.noteState("Sub/A.md") == .dirty)
        #expect(await environment.saveNote("Sub/A.md") == false)
        // A window that is closed no longer counts.
        first.stop()
        #expect(environment.noteState("Sub/A.md") == .closed)
    }
}

/// A value that a `@Sendable` closure of a test may change.
final class Box<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Value

    init(_ value: Value) { stored = value }

    var value: Value {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }
}

/// A place where a test holds something up until it lets it go (no pauses, no guessing).
final class Gate: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Void, Never>?
    private var opened = false
    private var waiting = false

    var isWaiting: Bool { lock.withLock { waiting } }

    func wait() async {
        await withCheckedContinuation { continuation in
            let pass = lock.withLock { () -> Bool in
                if opened { return true }
                self.continuation = continuation
                waiting = true
                return false
            }
            if pass { continuation.resume() }
        }
    }

    func open() {
        let held = lock.withLock { () -> CheckedContinuation<Void, Never>? in
            opened = true
            waiting = false
            defer { continuation = nil }
            return continuation
        }
        held?.resume()
    }
}

/// The backend of the tests that remembers with which confirmation each engine was built.
final class ConfirmationBackend: SyncBackend, @unchecked Sendable {
    private let base: MemorySyncBackend
    private let lock = NSLock()
    private var recorded: [Bool] = []

    init(_ base: MemorySyncBackend) { self.base = base }

    var confirmations: [Bool] { lock.withLock { recorded } }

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
        lock.withLock { recorded.append(allowMassDeletion) }
        return try await base.makeEngine(
            account: account, vault: vault, principal: principal, allowMassDeletion: allowMassDeletion,
            preparation: preparation)
    }
}
