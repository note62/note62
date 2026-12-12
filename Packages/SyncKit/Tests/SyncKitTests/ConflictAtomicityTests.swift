import Foundation
import Testing

@testable import SyncKit

/// Failure injection: fails the `occurrence`-th call (1-based) of an operation (several targets can be armed).
private actor Fault {
    struct Target: Sendable {
        var operation: String
        var occurrence: Int
    }

    private var targets: [Target] = []
    private var calls: [String: Int] = [:]

    func arm(_ target: Target...) { targets += target }

    func shouldFail(_ operation: String) -> Bool {
        calls[operation, default: 0] += 1
        return targets.contains { $0.operation == operation && $0.occurrence == calls[operation] }
    }
}

private struct InjectedFailure: Error, Equatable {}

private struct FaultyLocal: SyncLocalStore {
    let base: InMemoryLocalStore
    let fault: Fault
    /// Runs when a failure is injected (the user typing at the same moment).
    var onFailure: (@Sendable (InMemoryLocalStore) async -> Void)?
    /// Runs on the armed `stat` call (without failing it), just before it answers.
    var onStat: (@Sendable (InMemoryLocalStore) async -> Void)?

    private func check(_ operation: String) async throws {
        if await fault.shouldFail(operation) {
            await onFailure?(base)
            throw InjectedFailure()
        }
    }

    func scan() async throws -> [LocalFileInfo] { try await base.scan() }
    func stat(_ path: String) async throws -> LocalFileInfo? {
        if await fault.shouldFail("stat") { await onStat?(base) }
        return try await base.stat(path)
    }
    func read(_ path: String) async throws -> Data { try await base.read(path) }
    func write(_ data: Data, to path: String, expectedHash: String?) async throws -> Bool {
        try await check("write")
        return try await base.write(data, to: path, expectedHash: expectedHash)
    }
    func move(from source: String, to destination: String) async throws {
        try await base.move(from: source, to: destination)
    }
    func trash(_ path: String) async throws {
        try await check("trash")
        try await base.trash(path)
    }
}

private struct FaultyStorage: SyncStateStorage {
    let base: InMemoryStateStorage
    let fault: Fault
    var local: InMemoryLocalStore?
    var onStateFailure: (@Sendable (InMemoryLocalStore) async -> Void)?

    func loadState() async throws -> SyncState? { try await base.loadState() }
    func saveState(_ state: SyncState) async throws {
        if await fault.shouldFail("saveState") {
            if let local { await onStateFailure?(local) }
            throw InjectedFailure()
        }
        await base.saveState(state)
    }
    func baseContent(hash: String) async throws -> Data? { await base.baseContent(hash: hash) }
    func saveBaseContent(_ data: Data, hash: String) async throws {
        if await fault.shouldFail("saveBaseContent") { throw InjectedFailure() }
        await base.saveBaseContent(data, hash: hash)
    }
    func pruneBaseContent(keeping hashes: Set<String>) async throws { await base.pruneBaseContent(keeping: hashes) }
}

private struct FaultyHistory: SyncHistory {
    let base: any SyncHistory
    let fault: Fault

    func preserve(path: String, data: Data, reason: SyncHistoryReason) async throws {
        if await fault.shouldFail("preserve") { throw InjectedFailure() }
        try await base.preserve(path: path, data: data, reason: reason)
    }
}

/// One failure in the middle of a resolution.
private struct Case: Sendable, CustomTestStringConvertible {
    var name: String
    var resolution: ConflictResolution
    var target: Fault.Target
    var testDescription: String { name }

    static let all = [
        Case(
            name: "keepMine: history of the copy", resolution: .keepMine,
            target: .init(operation: "preserve", occurrence: 1)),
        Case(name: "keepMine: trash", resolution: .keepMine, target: .init(operation: "trash", occurrence: 1)),
        Case(name: "keepMine: state", resolution: .keepMine, target: .init(operation: "saveState", occurrence: 1)),
        Case(
            name: "keepRemote: history of the file", resolution: .keepRemote,
            target: .init(operation: "preserve", occurrence: 1)),
        Case(name: "keepRemote: write", resolution: .keepRemote, target: .init(operation: "write", occurrence: 1)),
        Case(
            name: "keepRemote: history of the copy", resolution: .keepRemote,
            target: .init(operation: "preserve", occurrence: 2)),
        Case(name: "keepRemote: trash", resolution: .keepRemote, target: .init(operation: "trash", occurrence: 1)),
        Case(name: "keepRemote: state", resolution: .keepRemote, target: .init(operation: "saveState", occurrence: 1)),
        Case(name: "keepBoth: state", resolution: .keepBoth, target: .init(operation: "saveState", occurrence: 1)),
        Case(
            name: "custom: base content", resolution: .custom(Data("mine and theirs\n".utf8)),
            target: .init(operation: "saveBaseContent", occurrence: 1)),
        Case(
            name: "custom: history of the file", resolution: .custom(Data("mine and theirs\n".utf8)),
            target: .init(operation: "preserve", occurrence: 1)),
        Case(
            name: "custom: write", resolution: .custom(Data("mine and theirs\n".utf8)),
            target: .init(operation: "write", occurrence: 1)),
        Case(
            name: "custom: history of the copy", resolution: .custom(Data("mine and theirs\n".utf8)),
            target: .init(operation: "preserve", occurrence: 2)),
        Case(
            name: "custom: trash", resolution: .custom(Data("mine and theirs\n".utf8)),
            target: .init(operation: "trash", occurrence: 1)),
        Case(
            name: "custom: state", resolution: .custom(Data("mine and theirs\n".utf8)),
            target: .init(operation: "saveState", occurrence: 1)),
    ]
}

/// `SyncEngine.resolve` is one step: a failure anywhere in it leaves the file, the copy and the conflict as they were.
@Suite struct ConflictAtomicityTests {
    let server = InMemoryRemoteServer()
    let clock = TestClock()

    private struct Fixture {
        var phone: TestDevice
        var conflict: SyncConflict
        var fault: Fault
        var engine: SyncEngine
    }

    /// A conflict on `Notes/a.md` ("PHONE" locally, "MAC" in the copy) and an engine whose stores fail on demand.
    private func fixture(
        onFailure: (@Sendable (InMemoryLocalStore) async -> Void)? = nil,
        onStat: (@Sendable (InMemoryLocalStore) async -> Void)? = nil,
        onStateFailure: (@Sendable (InMemoryLocalStore) async -> Void)? = nil
    ) async throws -> Fixture {
        let mac = TestDevice("Mac", server: server, clock: clock)
        let phone = TestDevice("Phone", server: server, clock: clock)
        await mac.edit("Notes/a.md", "a\nb\nc\n")
        try await mac.sync()
        try await phone.sync()
        await mac.edit("Notes/a.md", "a\nMAC\nc\n")
        await phone.edit("Notes/a.md", "a\nPHONE\nc\n")
        try await mac.sync()
        try await phone.sync()
        let listed = try await phone.engine.conflicts()
        let found = try #require(listed.first)
        let fault = Fault()
        let engine = SyncEngine(
            local: FaultyLocal(base: phone.local, fault: fault, onFailure: onFailure, onStat: onStat),
            adapter: InMemorySyncAdapter(server: server),
            storage: FaultyStorage(
                base: phone.storage, fault: fault, local: phone.local, onStateFailure: onStateFailure),
            history: FaultyHistory(base: CompositeSyncHistory([phone.history, phone.versions]), fault: fault),
            options: SyncOptions(deviceName: "Phone"), clock: { [clock] in clock.now })
        return Fixture(phone: phone, conflict: found, fault: fault, engine: engine)
    }

    @Test(arguments: Case.all)
    private func aFailureInTheMiddleRestoresTheStateBeforeTheAction(_ failing: Case) async throws {
        let setup = try await fixture()
        let (phone, found) = (setup.phone, setup.conflict)
        await setup.fault.arm(failing.target)
        await #expect(throws: InjectedFailure.self) {
            try await setup.engine.resolve(found.id, with: failing.resolution)
        }
        #expect(await phone.local.text("Notes/a.md") == "a\nPHONE\nc\n")
        #expect(await phone.local.text(found.copyPath) == "a\nMAC\nc\n")
        let open = try await phone.engine.conflicts().map(\.id)
        #expect(open == [found.id])
        let savedState = await phone.storage.state
        let stored = try #require(savedState)
        #expect(stored.conflicts.allSatisfy { $0.isOpen })
        // The resolution can still be done afterwards, and it does the same as without the failure.
        try await setup.engine.resolve(found.id, with: .keepRemote)
        #expect(await phone.local.text("Notes/a.md") == "a\nMAC\nc\n")
        #expect(await phone.local.data(found.copyPath) == nil)
    }

    @Test func rollbackNeverOverwritesWhatTheUserTypedMeanwhile() async throws {
        let setup = try await fixture(onFailure: { store in await store.put("Notes/a.md", "typed meanwhile\n") })
        let (phone, found) = (setup.phone, setup.conflict)
        await setup.fault.arm(.init(operation: "trash", occurrence: 1))
        await #expect(throws: ConflictError.changedMeanwhile("Notes/a.md")) {
            try await setup.engine.resolve(found.id, with: .keepRemote)
        }
        #expect(await phone.local.text("Notes/a.md") == "typed meanwhile\n")
        #expect(await phone.local.text(found.copyPath) == "a\nMAC\nc\n")
        let open = try await phone.engine.conflicts().map(\.id)
        #expect(open == [found.id])
    }

    @Test func aFileDeletedMeanwhileIsNotBroughtBack() async throws {
        let setup = try await fixture(onFailure: { store in await store.remove("Notes/a.md") })
        let (phone, found) = (setup.phone, setup.conflict)
        await setup.fault.arm(.init(operation: "trash", occurrence: 1))
        await #expect(throws: ConflictError.changedMeanwhile("Notes/a.md")) {
            try await setup.engine.resolve(found.id, with: .keepRemote)
        }
        #expect(await phone.local.data("Notes/a.md") == nil)
        let open = try await phone.engine.conflicts().map(\.id)
        #expect(open == [found.id])
    }

    @Test func theMemoryOfTheEngineIsNotLeftSettledAfterAFailure() async throws {
        let setup = try await fixture()
        await setup.fault.arm(.init(operation: "saveState", occurrence: 1))
        await #expect(throws: InjectedFailure.self) {
            try await setup.engine.resolve(setup.conflict.id, with: .keepMine)
        }
        let inMemory = await setup.engine.state.conflicts
        #expect(inMemory.allSatisfy { $0.isOpen })
    }

    @Test func aFailedSaveAfterTheSuccessIsNotAnErrorOfTheResolution() async throws {
        let setup = try await fixture()
        await setup.fault.arm(.init(operation: "saveState", occurrence: 2))
        try await setup.engine.resolve(setup.conflict.id, with: .keepMine)
        let saved = await setup.phone.storage.state
        #expect(saved?.conflicts.allSatisfy { !$0.isOpen } == true)
    }

    @Test func theFileThatWasReplacedIsTheOneThatComesBack() async throws {
        // The editor saved "B" after the start of the resolution; the rollback must bring back "B", not the older text.
        let setup = try await fixture(onStat: { store in await store.put("Notes/a.md", "editor saved B\n") })
        let phone = setup.phone
        await setup.fault.arm(.init(operation: "stat", occurrence: 2), .init(operation: "trash", occurrence: 1))
        await #expect(throws: InjectedFailure.self) {
            try await setup.engine.resolve(setup.conflict.id, with: .keepRemote)
        }
        #expect(await phone.local.text("Notes/a.md") == "editor saved B\n")
        #expect(await phone.local.text(setup.conflict.copyPath) == "a\nMAC\nc\n")
    }

    @Test func aFileDeletedBeforeKeepRemoteIsCreatedAndGoneAgainOnFailure() async throws {
        let setup = try await fixture()
        let phone = setup.phone
        await phone.local.remove("Notes/a.md")
        await setup.fault.arm(.init(operation: "trash", occurrence: 1))
        await #expect(throws: InjectedFailure.self) {
            try await setup.engine.resolve(setup.conflict.id, with: .keepRemote)
        }
        #expect(await phone.local.data("Notes/a.md") == nil)
        #expect(await phone.local.text(setup.conflict.copyPath) == "a\nMAC\nc\n")
        // Without a failure the remote version simply comes back.
        try await setup.engine.resolve(setup.conflict.id, with: .keepRemote)
        #expect(await phone.local.text("Notes/a.md") == "a\nMAC\nc\n")
    }

    @Test func aRollbackThatFailsSaysSoAndLeavesTheFileAsTheStepMadeIt() async throws {
        let setup = try await fixture()
        let phone = setup.phone
        // The trash fails, then the write that would put the file back fails too (the first write is the replacement).
        await setup.fault.arm(.init(operation: "trash", occurrence: 1), .init(operation: "write", occurrence: 2))
        await #expect(throws: ConflictError.rollbackFailed("Notes/a.md")) {
            try await setup.engine.resolve(setup.conflict.id, with: .keepRemote)
        }
        #expect(await phone.local.text("Notes/a.md") == "a\nMAC\nc\n")
        let open = try await phone.engine.conflicts().map(\.id)
        #expect(open == [setup.conflict.id])
        // The replaced text is in the history.
        let records = await phone.history.records
        let kept = records.contains { $0.path == "Notes/a.md" && $0.data == Data("a\nPHONE\nc\n".utf8) }
        #expect(kept)
    }

    @Test func aCopyThatCannotBeBroughtBackIsReportedWhileTheFileIsStillRestored() async throws {
        let setup = try await fixture()
        let phone = setup.phone
        // keepRemote: write 1 replaces the file; the state save fails; write 2 (the copy) fails; write 3 restores the file.
        await setup.fault.arm(.init(operation: "saveState", occurrence: 1), .init(operation: "write", occurrence: 2))
        await #expect(throws: ConflictError.rollbackFailed(setup.conflict.copyPath)) {
            try await setup.engine.resolve(setup.conflict.id, with: .keepRemote)
        }
        #expect(await phone.local.text("Notes/a.md") == "a\nPHONE\nc\n")
    }

    @Test func anOccupiedPlaceOfTheCopyIsNotOverwrittenByTheRollback() async throws {
        let box = PathBox()
        let setup = try await fixture(onStateFailure: { store in
            // The copy is in the trash by now; somebody puts another file there and also edits the note.
            await store.put(await box.path, "somebody made this\n")
            await store.put("Notes/a.md", "typed meanwhile\n")
        })
        await box.set(setup.conflict.copyPath)
        let phone = setup.phone
        await setup.fault.arm(.init(operation: "saveState", occurrence: 1))
        // The copy's place is reported (it is the first problem); the note is not overwritten either.
        await #expect(throws: ConflictError.changedMeanwhile(setup.conflict.copyPath)) {
            try await setup.engine.resolve(setup.conflict.id, with: .keepRemote)
        }
        #expect(await phone.local.text(setup.conflict.copyPath) == "somebody made this\n")
        #expect(await phone.local.text("Notes/a.md") == "typed meanwhile\n")
        let open = try await phone.engine.conflicts().map(\.id)
        #expect(open == [setup.conflict.id])
    }
}

private actor PathBox {
    private(set) var path = ""
    func set(_ path: String) { self.path = path }
}
