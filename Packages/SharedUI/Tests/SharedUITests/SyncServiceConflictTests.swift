import Foundation
import SyncKit
import Testing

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
        async let first: Void = service.withConflictEngine { _ in
            log.value.append("first begins")
            try await Task.sleep(for: .milliseconds(100))
            log.value.append("first ends")
        }
        try await Task.sleep(for: .milliseconds(20))
        async let second: Void = service.withConflictEngine { _ in log.value.append("second begins") }
        _ = try await (first, second)
        #expect(log.value == ["first begins", "first ends", "second begins"])
        service.stop()
    }

    @Test func replacingTheAccountWaitsForTheAction() async throws {
        let rig = try await Rig()
        let service = rig.service()
        service.start()
        await service.syncNow()
        let ended = Box(false)
        async let action: Void = service.withConflictEngine { _ in
            try await Task.sleep(for: .milliseconds(200))
            ended.value = true
        }
        try await Task.sleep(for: .milliseconds(30))
        try await service.setEnabled(false)
        // The account was changed only after the engine of the action was no longer needed.
        #expect(ended.value)
        try await action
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
        VaultSession.followLock(of: session.locks) {
            told.value += 1
            return true
        }
        session.locks.lock()
        #expect(await eventually { told.value == 1 })
        try await session.locks.unlock(password: "pw")
        #expect(await eventually { told.value == 2 })
        // It stops when the model is gone (the reaction says so).
        let gone = Box(0)
        VaultSession.followLock(of: session.locks) {
            gone.value += 1
            return false
        }
        session.locks.lock()
        #expect(await eventually { gone.value == 1 })
        try await session.locks.unlock(password: "pw")
        try await Task.sleep(for: .milliseconds(100))
        #expect(gone.value == 1)
    }
}

/// A value that a `@Sendable` closure of a test may change.
private final class Box<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Value

    init(_ value: Value) { stored = value }

    var value: Value {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }
}
