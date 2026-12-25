import Foundation
import Testing
import VaultKit

@testable import SyncKit

/// A local store that tells names apart by their unicode scalars (like ext4), where `String` keys would call the
/// NFC and NFD spellings of a name equal.
private actor ScalarStrictLocalStore: SyncLocalStore {
    struct Item {
        var spelling: String
        var data: Data
        var modified: Double
    }

    private var files: [[UInt32]: Item] = [:]
    private let clock: TestClock

    init(clock: TestClock) { self.clock = clock }

    private static func key(_ path: String) -> [UInt32] { path.unicodeScalars.map(\.value) }

    func put(_ path: String, _ text: String) {
        files[Self.key(path)] = Item(spelling: path, data: Data(text.utf8), modified: clock.now)
    }

    func spellings() -> [[UInt32]] { files.keys.sorted { $0.lexicographicallyPrecedes($1) } }

    func text(_ path: String) -> String? {
        files[Self.key(path)].flatMap { String(data: $0.data, encoding: .utf8) }
    }

    func scan() -> [LocalFileInfo] {
        files.values.map { LocalFileInfo(path: $0.spelling, size: Int64($0.data.count), modified: $0.modified) }
    }

    func stat(_ path: String) -> LocalFileInfo? {
        files[Self.key(path)].map { LocalFileInfo(path: path, size: Int64($0.data.count), modified: $0.modified) }
    }

    func read(_ path: String) throws -> Data {
        guard let item = files[Self.key(path)] else { throw InMemoryStoreError.notFound(path) }
        return item.data
    }

    func write(_ data: Data, to path: String, expectedHash: String?) -> Bool {
        switch (expectedHash, files[Self.key(path)]) {
        case (nil, nil): break
        case (let expected?, let item?) where ContentHash.sha256Hex(item.data) == expected: break
        default: return false
        }
        files[Self.key(path)] = Item(spelling: path, data: data, modified: clock.now)
        return true
    }

    func move(from source: String, to destination: String) throws {
        guard let item = files[Self.key(source)] else { throw InMemoryStoreError.notFound(source) }
        files[Self.key(source)] = nil
        files[Self.key(destination)] = Item(spelling: destination, data: item.data, modified: item.modified)
    }

    func trash(_ path: String) throws {
        guard files[Self.key(path)] != nil else { throw InMemoryStoreError.notFound(path) }
        files[Self.key(path)] = nil
    }
}

@Suite struct SyncEngineReviewTests {
    let server = InMemoryRemoteServer()
    let clock = TestClock()

    private func device(
        _ name: String, capabilities: SyncCapabilities = .full, options: ((inout SyncOptions) -> Void)? = nil
    ) -> TestDevice {
        TestDevice(name, server: server, clock: clock, capabilities: capabilities, options: options)
    }

    // MARK: Oversized files are skipped, not absent

    @Test func localFileThatGrewBeyondTheLimitIsNotTreatedAsDeleted() async throws {
        let mac = device("Mac") { $0.maximumFileSize = 10 }
        await mac.edit("a.md", "small\n")
        try await mac.sync()
        await mac.edit("a.md", "0123456789ABCDEF")
        let report = try await mac.sync()
        #expect(report.skipped == ["a.md"])
        #expect(report.deletedRemote.isEmpty)
        #expect(await server.text("a.md") == "small\n")
        #expect(await mac.local.text("a.md") == "0123456789ABCDEF")
    }

    @Test func remoteFileThatGrewBeyondTheLimitDoesNotTrashTheLocalCopy() async throws {
        let mac = device("Mac") { $0.maximumFileSize = 10 }
        let phone = device("Phone")
        await mac.edit("a.md", "small\n")
        try await mac.sync()
        try await phone.sync()
        await phone.edit("a.md", "0123456789ABCDEF")
        try await phone.sync()
        let report = try await mac.sync()
        #expect(report.skipped == ["a.md"])
        #expect(report.deletedLocal.isEmpty)
        #expect(await mac.local.trashed.isEmpty)
        #expect(await mac.local.text("a.md") == "small\n")
    }

    // MARK: Deletion safeguard counts only what is synchronized

    @Test func filterThatExcludesSynchronizedFilesDoesNotTripTheDeletionSafeguard() async throws {
        let mac = device("Mac")
        for index in 0..<12 { await mac.edit("n\(index).md", "note \(index)\n") }
        try await mac.sync()
        let narrowed = SyncEngine(
            local: mac.local, adapter: InMemorySyncAdapter(server: server), storage: mac.storage,
            options: SyncOptions(deviceName: "Mac", filter: SyncFilter(extraPatterns: ["n?.md"])),
            clock: { [clock] in clock.now })
        let report = try await narrowed.sync()
        #expect(report.deletedLocal.isEmpty && report.deletedRemote.isEmpty)
        #expect(await mac.local.paths().count == 12)
    }

    // MARK: A moved file is verified before its metadata is trusted

    @Test func fileEditedBetweenTheHashCheckAndTheLocalMoveIsUploadedLater() async throws {
        let withHash: SyncCapabilities = [.conditionalWrite, .contentHash]
        let mac = device("Mac", capabilities: withHash)
        let phone = device("Phone", capabilities: withHash)
        await mac.edit("old.md", "content that is moved\n")
        try await mac.sync()
        try await phone.sync()
        await mac.local.remove("old.md")
        await mac.edit("new.md", "content that is moved\n")
        try await mac.sync()

        let clock = self.clock
        await phone.local.setBeforeOperation { store, operation in
            guard operation == "move" else { return }
            await store.put("old.md", "edited by the user meanwhile\n")
            clock.advance(by: 100)  // old enough for the recorded size and time to be trusted, were they recorded
        }
        try await phone.sync()
        await phone.local.setBeforeOperation(nil)
        try await phone.sync(advance: 100)
        #expect(await server.text("new.md") == "edited by the user meanwhile\n")
        try await mac.sync()
        #expect(await mac.local.text("new.md") == "edited by the user meanwhile\n")
    }

    // MARK: Existing local files keep the spelling of the scan

    @Test func decomposedLocalFileNameIsReadAndReplacedUnderItsOwnSpelling() async throws {
        let store = ScalarStrictLocalStore(clock: clock)
        let history = InMemorySyncHistory()
        let engine = SyncEngine(
            local: store, adapter: InMemorySyncAdapter(server: server), storage: InMemoryStateStorage(),
            history: history, options: SyncOptions(deviceName: "Linux"), clock: { [clock] in clock.now })
        let decomposed = "cafe\u{301}.md"
        await store.put(decomposed, "one\n")
        clock.advance(by: 10)
        var report = try await engine.sync()
        #expect(report.failed.isEmpty)
        #expect(report.uploaded == ["caf\u{E9}.md"])
        #expect(await server.text("caf\u{E9}.md") == "one\n")

        await store.put(decomposed, "two\n")
        clock.advance(by: 10)
        report = try await engine.sync()
        #expect(report.failed.isEmpty)
        #expect(await server.text("caf\u{E9}.md") == "two\n")

        await server.put("caf\u{E9}.md", "three\n")
        clock.advance(by: 10)
        report = try await engine.sync()
        #expect(report.failed.isEmpty)
        #expect(report.downloaded == ["caf\u{E9}.md"])
        #expect(await store.text(decomposed) == "three\n")
        #expect(await store.spellings().count == 1)  // replaced in place, no second spelling next to it
    }

    // MARK: Incomplete scans and edits during preservation

    /// A store whose scan fails the way `VaultLocalStore` does for a folder it cannot read.
    private actor UnreadableSubfolderStore: SyncLocalStore {
        let inner: InMemoryLocalStore
        var unreadable = false
        init(_ inner: InMemoryLocalStore) { self.inner = inner }
        func makeUnreadable() { unreadable = true }
        func scan() async throws -> [LocalFileInfo] {
            try VaultLocalStore.requireComplete(try await inner.scan(), unreadable: unreadable ? ["Sub"] : [])
        }
        func stat(_ path: String) async throws -> LocalFileInfo? { try await inner.stat(path) }
        func read(_ path: String) async throws -> Data { try await inner.read(path) }
        func write(_ data: Data, to path: String, expectedHash: String?) async throws -> Bool {
            try await inner.write(data, to: path, expectedHash: expectedHash)
        }
        func move(from source: String, to destination: String) async throws {
            try await inner.move(from: source, to: destination)
        }
        func trash(_ path: String) async throws { try await inner.trash(path) }
    }

    @Test func incompleteScanIsAnErrorNotAMassDeletion() async throws {
        let files = InMemoryLocalStore(clock: clock)
        await files.put("Sub/a.md", "a\n")
        let store = UnreadableSubfolderStore(files)
        let engine = SyncEngine(
            local: store, adapter: InMemorySyncAdapter(server: server), storage: InMemoryStateStorage(),
            options: SyncOptions(deviceName: "Mac"), clock: { [clock] in clock.now })
        try await engine.sync()
        #expect(await server.text("Sub/a.md") == "a\n")
        await store.makeUnreadable()
        await #expect(throws: LocalScanError.incomplete(unreadable: ["Sub"])) { try await engine.sync() }
        #expect(await server.text("Sub/a.md") == "a\n")
    }

    /// With the real file system; root (as in the Linux CI container) ignores permissions, so not there.
    @Test(.enabled(if: geteuid() != 0))
    func unreadableFolderIsAnErrorNotAMassDeletion() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("scan-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let sub = directory.appendingPathComponent("Sub")
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: sub.path)
            try? FileManager.default.removeItem(at: directory)
        }
        let store = VaultLocalStore(vault: try Vault.open(at: directory))
        #expect(try await store.write(Data("a\n".utf8), to: "Sub/a.md", expectedHash: nil))
        let engine = SyncEngine(
            local: store, adapter: InMemorySyncAdapter(server: server), storage: InMemoryStateStorage(),
            options: SyncOptions(deviceName: "Mac"), clock: { [clock] in clock.now })
        try await engine.sync()
        #expect(await server.text("Sub/a.md") == "a\n")
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: sub.path)
        await #expect(throws: LocalScanError.incomplete(unreadable: ["Sub"])) { try await engine.sync() }
        #expect(await server.text("Sub/a.md") == "a\n")
    }

    @Test func fileSavedWhileTheDeletionIsBeingPreservedIsUploadedNotTrashed() async throws {
        let mac = device("Mac")
        let phone = device("Phone")
        await mac.edit("a.md", "one\n")
        await mac.edit("stays.md", "stays\n")
        try await mac.sync()
        try await phone.sync()
        try await phone.local.remove("a.md")
        try await phone.sync()  // deleted on the server

        struct EditingHistory: SyncHistory {
            let local: InMemoryLocalStore
            func preserve(path: String, data: Data, reason: SyncHistoryReason) async throws {
                await local.put(path, "edited meanwhile\n")
            }
        }
        let engine = SyncEngine(
            local: mac.local, adapter: InMemorySyncAdapter(server: server), storage: mac.storage,
            history: EditingHistory(local: mac.local), options: SyncOptions(deviceName: "Mac"),
            clock: { [clock] in clock.now })
        clock.advance(by: 10)
        let report = try await engine.sync()
        #expect(report.deletedLocal.isEmpty)
        #expect(await mac.local.trashed.isEmpty)
        #expect(await server.text("a.md") == "edited meanwhile\n")
    }

    @Test func stateIsSavedBeforeBaseContentsAreNotNeededAnymore() async throws {
        actor Log {
            var calls: [String] = []
            func add(_ call: String) { calls.append(call) }
        }
        struct RecordingStorage: SyncStateStorage {
            let inner = InMemoryStateStorage()
            let log: Log
            func loadState() async throws -> SyncState? { try await inner.loadState() }
            func saveState(_ state: SyncState) async throws {
                await log.add("save")
                try await inner.saveState(state)
            }
            func baseContent(hash: String) async throws -> Data? { try await inner.baseContent(hash: hash) }
            func saveBaseContent(_ data: Data, hash: String) async throws {
                try await inner.saveBaseContent(data, hash: hash)
            }
            func pruneBaseContent(keeping hashes: Set<String>) async throws {
                await log.add("prune")
                try await inner.pruneBaseContent(keeping: hashes)
            }
        }
        let log = Log()
        let local = InMemoryLocalStore(clock: clock)
        await local.put("a.md", "a\n")
        let engine = SyncEngine(
            local: local, adapter: InMemorySyncAdapter(server: server), storage: RecordingStorage(log: log),
            options: SyncOptions(deviceName: "Mac"), clock: { [clock] in clock.now })
        try await engine.sync()
        #expect(await log.calls.suffix(2) == ["save", "prune"])
    }
}
