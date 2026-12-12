import Foundation
import Testing

@testable import SyncKit

/// One-shot failure injection: fails the `occurrence`-th call (1-based) of an operation, once.
private actor Fault {
    struct Target: Sendable {
        var operation: String
        var occurrence: Int
    }

    private var target: Target?
    private var calls: [String: Int] = [:]

    func arm(_ target: Target) { self.target = target }

    func shouldFail(_ operation: String) -> Bool {
        calls[operation, default: 0] += 1
        guard let target, target.operation == operation, target.occurrence == calls[operation] else { return false }
        self.target = nil
        return true
    }
}

private struct InjectedFailure: Error, Equatable {}

private struct FaultyLocal: SyncLocalStore {
    let base: InMemoryLocalStore
    let fault: Fault
    /// Runs when a failure is injected (the user typing at the same moment).
    var onFailure: (@Sendable (InMemoryLocalStore) async -> Void)?

    private func check(_ operation: String) async throws {
        if await fault.shouldFail(operation) {
            await onFailure?(base)
            throw InjectedFailure()
        }
    }

    func scan() async throws -> [LocalFileInfo] { try await base.scan() }
    func stat(_ path: String) async throws -> LocalFileInfo? { try await base.stat(path) }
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

    func loadState() async throws -> SyncState? { try await base.loadState() }
    func saveState(_ state: SyncState) async throws {
        if await fault.shouldFail("saveState") { throw InjectedFailure() }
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
    private func fixture(onFailure: (@Sendable (InMemoryLocalStore) async -> Void)? = nil) async throws -> Fixture {
        let mac = TestDevice("Mac", server: server, clock: clock)
        let phone = TestDevice("Phone", server: server, clock: clock)
        await mac.edit("Notes/a.md", "a\nb\nc\n")
        try await mac.sync()
        try await phone.sync()
        await mac.edit("Notes/a.md", "a\nMAC\nc\n")
        await phone.edit("Notes/a.md", "a\nPHONE\nc\n")
        try await mac.sync()
        try await phone.sync()
        let found = try #require(try await phone.engine.conflicts().first)
        let fault = Fault()
        let engine = SyncEngine(
            local: FaultyLocal(base: phone.local, fault: fault, onFailure: onFailure),
            adapter: InMemorySyncAdapter(server: server), storage: FaultyStorage(base: phone.storage, fault: fault),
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
        let stored = try #require(await phone.storage.state)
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
        #expect(try await phone.engine.conflicts().map(\.id) == [found.id])
    }

    @Test func aFileDeletedMeanwhileIsNotBroughtBack() async throws {
        let setup = try await fixture(onFailure: { store in await store.remove("Notes/a.md") })
        let (phone, found) = (setup.phone, setup.conflict)
        await setup.fault.arm(.init(operation: "trash", occurrence: 1))
        await #expect(throws: ConflictError.changedMeanwhile("Notes/a.md")) {
            try await setup.engine.resolve(found.id, with: .keepRemote)
        }
        #expect(await phone.local.data("Notes/a.md") == nil)
        #expect(try await phone.engine.conflicts().map(\.id) == [found.id])
    }
}
