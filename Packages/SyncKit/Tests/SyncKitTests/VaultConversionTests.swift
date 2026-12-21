import Foundation
import Testing

@testable import SyncKit

/// The conversion of a vault to a new empty place (issue #631): upload, verification, cleaning up, and the promise that
/// the local vault and the old place are never touched.
@Suite struct VaultConversionTests {
    private let secret = "Zlatý poklad pod dubem"
    private let options = SyncOptions(deviceName: "Mac", timeZone: TimeZone(identifier: "UTC") ?? .gmt)

    private func vault(_ clock: TestClock) async -> InMemoryLocalStore {
        let local = InMemoryLocalStore(clock: clock)
        await local.put("Projekty/Tajný plán.md", "# Plán\n\(secret)\n")
        await local.put("Deník/2026-12-13.md", "Dnes jsem našel \(secret).\n")
        await local.put("Přílohy/obrázek.png", Data([0x89, 0x50, 0x4E, 0x47, 0x00, 0xFF]))
        await local.put("Úvod.md", "Ahoj\n")
        return local
    }

    private func snapshot(_ local: InMemoryLocalStore) async -> [String: Data] {
        var result: [String: Data] = [:]
        for path in await local.paths() { result[path] = await local.data(path) }
        return result
    }

    private func newEncryptedVault(on raw: any SyncAdapter) async throws -> VaultEncryption.Unlocked {
        let made = try VaultEncryption.makeVault(password: testPassword, configuration: fastEncryption)
        return try await VaultEncryption.create(on: raw, vault: made, configuration: fastEncryption)
    }

    // MARK: Readable to encrypted

    @Test func uploadsTheWholeVaultEncryptedAndTheServerSeesNothingReadable() async throws {
        let local = await vault(TestClock())
        let before = await snapshot(local)
        let server = InMemoryRemoteServer()
        let created = try await newEncryptedVault(on: InMemorySyncAdapter(server: server))
        let storage = InMemoryStateStorage()

        let outcome = try await VaultConversion.transfer(
            local: local, destination: created.adapter, options: options, storage: storage)

        #expect(outcome.fileCount == 4)
        #expect(outcome.sampleCount == 4)
        #expect(outcome.skipped.isEmpty)
        let stored = await storedFiles(server)
        #expect(stored.count == 4)
        for (path, data) in await server.snapshot {
            #expect(!path.contains("plán"))
            #expect(data.range(of: Data(secret.utf8)) == nil)
        }
        #expect(await snapshot(local) == before)
    }

    @Test func anotherDeviceOpensTheNewVaultWithThePasswordAndGetsEverything() async throws {
        let clock = TestClock()
        let local = await vault(clock)
        let server = InMemoryRemoteServer()
        let created = try await newEncryptedVault(on: InMemorySyncAdapter(server: server))
        _ = try await VaultConversion.transfer(
            local: local, destination: created.adapter, options: options, storage: InMemoryStateStorage())

        let opened = try await openVault(on: server)
        let phone = TestDevice("Phone", clock: clock, encrypted: opened.adapter)
        let report = try await phone.sync()
        let paths = await local.paths()
        #expect(Set(report.downloaded) == Set(paths))
        for path in paths {
            let expected = await local.data(path)
            let received = await phone.local.data(path)
            #expect(received == expected)
        }
    }

    @Test func theStateOfTheConversionIsWhatTheSynchronizationOfTheNewPlaceGoesOnWith() async throws {
        let clock = TestClock()
        let local = await vault(clock)
        let server = InMemoryRemoteServer()
        let created = try await newEncryptedVault(on: InMemorySyncAdapter(server: server))
        let storage = InMemoryStateStorage()
        _ = try await VaultConversion.transfer(
            local: local, destination: created.adapter, options: options, storage: storage)

        // The engine of the new place, later, with the state the conversion left: nothing to upload or download.
        let engine = SyncEngine(local: local, adapter: created.adapter, storage: storage, options: options)
        let report = try await engine.sync()
        #expect(report.uploaded.isEmpty && report.downloaded.isEmpty && report.stateWasReset == false)
        #expect(report.failed.isEmpty)
    }

    @Test func aNameOverTheLimitStopsBeforeAnythingIsUploaded() async throws {
        let local = await vault(TestClock())
        await local.put(String(repeating: "dlouhý", count: 40) + ".md", "x")
        let server = InMemoryRemoteServer()
        let created = try await newEncryptedVault(on: InMemorySyncAdapter(server: server))

        await #expect(throws: VaultConversion.Failure.self) {
            try await VaultConversion.transfer(
                local: local, destination: created.adapter, options: options, storage: InMemoryStateStorage())
        }
        #expect(await storedFiles(server).isEmpty)
        do {
            _ = try await VaultConversion.transfer(
                local: local, destination: created.adapter, options: options, storage: InMemoryStateStorage())
        } catch VaultConversion.Failure.namesTooLong(let names) {
            #expect(names.count == 1)
        }
    }

    // MARK: Encrypted to readable

    @Test func uploadsTheVaultReadableToANewPlaceAndKeepsTheStateForIt() async throws {
        let clock = TestClock()
        let local = await vault(clock)
        let server = InMemoryRemoteServer()
        let target = PlaintextGuardAdapter(InMemorySyncAdapter(server: server))
        let storage = InMemoryStateStorage()

        let outcome = try await VaultConversion.transfer(
            local: local, destination: target, options: options, storage: storage)

        #expect(outcome.fileCount == 4)
        #expect(await server.text("Úvod.md") == "Ahoj\n")
        #expect(await server.data(VaultHeader.fileName) == nil)
        let engine = SyncEngine(local: local, adapter: target, storage: storage, options: options)
        let report = try await engine.sync()
        #expect(report.madeNoChanges)
    }

    @Test func aPlaceWithOnlyTheSharedVaultIDCountsAsEmpty() async throws {
        let local = await vault(TestClock())
        let server = InMemoryRemoteServer()
        // A new note62d writes the shared ID at its start (#1008).
        let id = SharedVaultID.encode(UUID())
        await server.put(SyncedMetadata.vaultIDFile, id)
        let target = PlaintextGuardAdapter(InMemorySyncAdapter(server: server))
        #expect(try await VaultEncryption.inspect(target) == .plain(isEmpty: true))

        let outcome = try await VaultConversion.transfer(
            local: local, destination: target, options: options, storage: InMemoryStateStorage())

        #expect(outcome.fileCount == 4)
        #expect(await server.data(SyncedMetadata.vaultIDFile) == id)
    }

    @Test func anEncryptedVaultCanBeMadeWhereOnlyTheSharedVaultIDIs() async throws {
        let local = await vault(TestClock())
        let server = InMemoryRemoteServer()
        let id = SharedVaultID.encode(UUID())
        await server.put(SyncedMetadata.vaultIDFile, id)
        let created = try await newEncryptedVault(on: InMemorySyncAdapter(server: server))

        let outcome = try await VaultConversion.transfer(
            local: local, destination: created.adapter, options: options, storage: InMemoryStateStorage())

        #expect(outcome.fileCount == 4)
        #expect(await created.adapter.listingProblems().isEmpty)
        #expect(await server.data(SyncedMetadata.vaultIDFile) == id)
    }

    // MARK: A place that is not empty

    @Test func aPlaceThatIsNotEmptyIsRefusedAndNothingIsWritten() async throws {
        let local = await vault(TestClock())
        let server = InMemoryRemoteServer()
        await server.put("cizí.md", "cizí\n")
        let before = await server.snapshot

        await #expect(throws: VaultConversion.Failure.destinationNotEmpty) {
            try await VaultConversion.transfer(
                local: local, destination: PlaintextGuardAdapter(InMemorySyncAdapter(server: server)),
                options: options, storage: InMemoryStateStorage())
        }
        #expect(await server.snapshot == before)
        await #expect(throws: VaultEncryptionError.remoteNotEmpty) {
            _ = try await newEncryptedVault(on: InMemorySyncAdapter(server: server))
        }
        #expect(await server.snapshot == before)
    }

    // MARK: Failures and cancellation leave the old state and a clean new place

    private final class ConversionCounter: @unchecked Sendable {
        private let lock = NSLock()
        private var value = 0
        func next() -> Int {
            lock.withLock {
                value += 1; return value
            }
        }
    }

    @Test func aFailureInTheMiddleOfTheUploadLeavesTheLocalVaultAndCanBeCleanedUp() async throws {
        let local = await vault(TestClock())
        let before = await snapshot(local)
        let server = InMemoryRemoteServer()
        let hooks = AdapterHooks()
        let place = ConversionPlace(FaultInjectingAdapter(InMemorySyncAdapter(server: server), hooks: hooks))
        let created = try await newEncryptedVault(on: place.adapter)
        let writes = ConversionCounter()
        hooks.setFault { operation, _ in operation == "write" && writes.next() == 3 ? .networkBefore : nil }

        await #expect(throws: SyncAdapterError.self) {
            try await VaultConversion.transfer(
                local: local, destination: created.adapter, options: options, storage: InMemoryStateStorage())
        }
        #expect(await storedFiles(server).count == 2)  // something was uploaded
        hooks.setFault(nil)
        let left = await place.clean()
        #expect(left.isEmpty)
        #expect(await server.paths().isEmpty)  // the header too
        #expect(await snapshot(local) == before)
    }

    @Test func aFileThatFailsAloneStopsTheConversionWithItsPath() async throws {
        let local = await vault(TestClock())
        let server = InMemoryRemoteServer()
        let hooks = AdapterHooks()
        let created = try await newEncryptedVault(
            on: FaultInjectingAdapter(InMemorySyncAdapter(server: server), hooks: hooks))
        // A file the engine cannot read is a failure of that path, not of the run.
        await local.setBeforeOperation { store, operation in
            if operation == "read" { await store.remove("Úvod.md") }
        }

        do {
            _ = try await VaultConversion.transfer(
                local: local, destination: created.adapter, options: options, storage: InMemoryStateStorage())
            Issue.record("the conversion should fail")
        } catch VaultConversion.Failure.transferFailed(let failures) {
            #expect(failures.contains { $0.path == "Úvod.md" })
        }
    }

    @Test func cancellingStopsTheUploadAndTheNewPlaceCanBeCleaned() async throws {
        let local = await vault(TestClock())
        let before = await snapshot(local)
        let server = InMemoryRemoteServer()
        let place = ConversionPlace(InMemorySyncAdapter(server: server))
        let created = try await newEncryptedVault(on: place.adapter)
        let box = TaskBox()

        let task = Task {
            try await VaultConversion.transfer(
                local: local, destination: created.adapter, options: options, storage: InMemoryStateStorage(),
                progress: { progress in if progress.phase == .uploading && progress.handled >= 2 { box.cancel() } })
        }
        box.set(task)
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(await storedFiles(server).count < 4)

        #expect(await place.clean().isEmpty)
        #expect(await server.paths().isEmpty)
        #expect(await snapshot(local) == before)
    }

    private final class TaskBox: @unchecked Sendable {
        private let lock = NSLock()
        private var task: Task<VaultConversion.Outcome, any Error>?
        func set(_ task: Task<VaultConversion.Outcome, any Error>) { lock.withLock { self.task = task } }
        func cancel() { lock.withLock { task }?.cancel() }
    }

    @Test func aPlaceThatChangedMeanwhileFailsAndNeverChangesTheLocalVault() async throws {
        let local = await vault(TestClock())
        let before = await snapshot(local)
        let server = InMemoryRemoteServer()
        let hooks = AdapterHooks()
        let target = PlaintextGuardAdapter(FaultInjectingAdapter(InMemorySyncAdapter(server: server), hooks: hooks))
        let once = ConversionCounter()
        hooks.setInterleave { operation, path in
            // Somebody else writes the same file just before this one does.
            if operation == "write", path == "Úvod.md", once.next() == 1 { await server.put("Úvod.md", "někdo jiný\n") }
        }

        await #expect(throws: VaultConversion.Failure.self) {
            try await VaultConversion.transfer(
                local: local, destination: target, options: options, storage: InMemoryStateStorage())
        }
        #expect(await snapshot(local) == before)
    }

    // MARK: Verification

    /// An adapter that gives back other content than was written.
    private struct TamperingAdapter: SyncAdapter {
        let base: any SyncAdapter
        var identifier: String { base.identifier }
        var capabilities: SyncCapabilities { base.capabilities }
        func list(since token: String?) async throws -> RemoteListing { try await base.list(since: token) }
        func stat(_ path: String) async throws -> RemoteFileInfo? { try await base.stat(path) }
        func read(_ path: String) async throws -> RemoteFile {
            var file = try await base.read(path)
            file.data = Data(file.data.map { $0 ^ 0x01 })
            return file
        }
        func write(_ path: String, data: Data, condition: WriteCondition) async throws -> RemoteFileInfo {
            try await base.write(path, data: data, condition: condition)
        }
        func move(from source: String, to destination: String) async throws -> RemoteFileInfo {
            try await base.move(from: source, to: destination)
        }
        func delete(_ path: String, ifVersion version: String?) async throws {
            try await base.delete(path, ifVersion: version)
        }
        func listingProblems() async -> [ListingIssue] { await base.listingProblems() }
        func removeUnaddressableName(_ issue: ListingIssue) async throws {
            try await base.removeUnaddressableName(issue)
        }
    }

    @Test func contentThatDoesNotComeBackAsUploadedFailsTheVerification() async throws {
        let local = await vault(TestClock())
        let server = InMemoryRemoteServer()
        let target = TamperingAdapter(base: InMemorySyncAdapter(server: server))

        do {
            _ = try await VaultConversion.transfer(
                local: local, destination: target, options: options, storage: InMemoryStateStorage())
            Issue.record("the verification should fail")
        } catch VaultConversion.Failure.verificationFailed {
        }
    }

    @Test func aServerThatKeptNothingFailsTheVerification() async throws {
        let local = await vault(TestClock())
        let server = InMemoryRemoteServer()
        let hooks = AdapterHooks()
        let target = FaultInjectingAdapter(InMemorySyncAdapter(server: server), hooks: hooks)
        // The server acknowledges the writes of one file and drops it.
        hooks.setInterleave { operation, _ in
            if operation == "list", await server.paths().contains("Úvod.md") { await server.remove("Úvod.md") }
        }

        await #expect(throws: VaultConversion.Failure.self) {
            try await VaultConversion.transfer(
                local: local, destination: target, options: options, storage: InMemoryStateStorage())
        }
    }

    @Test func theSampleIsSpreadOverTheSortedPathsAndIncludesBothEnds() {
        let paths = (0..<100).map { String(format: "%03d", $0) }
        let sample = VaultConversion.spread(paths, count: 25)
        #expect(sample.count == 25 && sample.first == "000" && sample.last == "099")
        #expect(VaultConversion.spread(["a", "b"], count: 25) == ["a", "b"])
    }

    // MARK: Cleaning up removes only what the conversion wrote

    @Test func aPlaceThatWasNotEmptyIsNotCleanedBecauseNothingWasWritten() async throws {
        let server = InMemoryRemoteServer()
        let place = ConversionPlace(InMemorySyncAdapter(server: server))
        // Another Mac converted to the same place first.
        _ = try await newEncryptedVault(on: InMemorySyncAdapter(server: server))
        await server.put("n62-x", "foreign\n")
        let before = await server.snapshot

        await #expect(throws: VaultEncryptionError.self) { _ = try await newEncryptedVault(on: place.adapter) }
        await #expect(throws: VaultConversion.Failure.destinationNotEmpty) {
            try await VaultConversion.transfer(
                local: await vault(TestClock()), destination: PlaintextGuardAdapter(place.adapter), options: options,
                storage: InMemoryStateStorage())
        }
        #expect(!place.hasWritten)
        #expect(await place.clean().isEmpty)
        #expect(await server.snapshot == before)
    }

    @Test func whatSomebodyElseWroteMeanwhileOrChangedStaysWhenCleaning() async throws {
        let server = InMemoryRemoteServer()
        let hooks = AdapterHooks()
        let place = ConversionPlace(FaultInjectingAdapter(InMemorySyncAdapter(server: server), hooks: hooks))
        let created = try await newEncryptedVault(on: place.adapter)
        let writes = ConversionCounter()
        hooks.setFault { operation, _ in operation == "write" && writes.next() == 3 ? .networkBefore : nil }
        await #expect(throws: SyncAdapterError.self) {
            try await VaultConversion.transfer(
                local: await vault(TestClock()), destination: created.adapter, options: options,
                storage: InMemoryStateStorage())
        }
        hooks.setFault(nil)
        await server.put("foreign-file", "not ours\n")
        let ours = try #require(await server.paths().first { $0 != "foreign-file" && $0 != VaultHeader.fileName })
        await server.put(ours, "changed by somebody\n")

        #expect(await place.clean().isEmpty)
        #expect(await server.text("foreign-file") == "not ours\n")
        #expect(await server.text(ours) == "changed by somebody\n")
        #expect(await server.data(VaultHeader.fileName) == nil)
    }

    @Test func aWriteWhoseAnswerWasLostIsCleanedToo() async throws {
        let server = InMemoryRemoteServer()
        let hooks = AdapterHooks()
        let place = ConversionPlace(FaultInjectingAdapter(InMemorySyncAdapter(server: server), hooks: hooks))
        let writes = ConversionCounter()
        hooks.setFault { operation, _ in operation == "write" && writes.next() == 2 ? .networkAfter : nil }

        await #expect(throws: SyncAdapterError.self) {
            try await VaultConversion.transfer(
                local: await vault(TestClock()), destination: PlaintextGuardAdapter(place.adapter), options: options,
                storage: InMemoryStateStorage())
        }
        hooks.setFault(nil)
        #expect(await place.clean().isEmpty)
        #expect(await server.paths().isEmpty)
    }

    @Test func anObjectOfAnotherSizeAfterALostAnswerIsNotTakenForOurs() async throws {
        let server = InMemoryRemoteServer()
        let hooks = AdapterHooks()
        let place = ConversionPlace(FaultInjectingAdapter(InMemorySyncAdapter(server: server), hooks: hooks))
        let writes = ConversionCounter()
        hooks.setFault { operation, _ in operation == "write" && writes.next() == 1 ? .networkAfter : nil }
        await #expect(throws: SyncAdapterError.self) {
            try await VaultConversion.transfer(
                local: await vault(TestClock()), destination: PlaintextGuardAdapter(place.adapter), options: options,
                storage: InMemoryStateStorage())
        }
        hooks.setFault(nil)
        let path = try #require(await server.paths().first)
        await server.put(path, "somebody else wrote a file of another size here\n")

        // Not removed, but reported: it may be ours after all.
        #expect(await place.clean() == [path])
        #expect(await server.text(path) == "somebody else wrote a file of another size here\n")
    }

    @Test func anObjectOfTheSameSizeButOtherContentAfterALostAnswerIsNotRemoved() async throws {
        let server = InMemoryRemoteServer()
        let hooks = AdapterHooks()
        let place = ConversionPlace(FaultInjectingAdapter(InMemorySyncAdapter(server: server), hooks: hooks))
        let writes = ConversionCounter()
        hooks.setFault { operation, _ in operation == "write" && writes.next() == 1 ? .networkAfter : nil }
        await #expect(throws: SyncAdapterError.self) {
            try await VaultConversion.transfer(
                local: await vault(TestClock()), destination: PlaintextGuardAdapter(place.adapter), options: options,
                storage: InMemoryStateStorage())
        }
        hooks.setFault(nil)
        let path = try #require(await server.paths().first)
        let size = try #require(await server.data(path)).count
        // The header of another conversion, for instance: the same length, other bytes.
        let foreign = Data(repeating: 0x41, count: size)
        await server.put(path, foreign)

        #expect(await place.clean() == [path])
        #expect(await server.data(path) == foreign)
    }

    @Test func filesThatWaitAreReportedAsNotSettledNotAsAChangedPlace() {
        var report = SyncReport()
        report.deferred = ["a.md"]
        #expect(throws: VaultConversion.Failure.notSettled) { try VaultConversion.check(report) }
    }

    @Test func filesOverTheLimitAreLeftOutAndReported() async throws {
        let local = await vault(TestClock())
        await local.put("velký.bin", Data(count: 2_000))
        var small = options
        small.maximumFileSize = 1_000
        let server = InMemoryRemoteServer()

        let outcome = try await VaultConversion.transfer(
            local: local, destination: PlaintextGuardAdapter(InMemorySyncAdapter(server: server)),
            options: small, storage: InMemoryStateStorage())

        #expect(outcome.fileCount == 4)
        #expect(outcome.skipped == ["velký.bin"])
        #expect(await server.data("velký.bin") == nil)
    }
}
