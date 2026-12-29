import Foundation
import Testing
import VaultKit

@testable import SyncKit

/// The marks of the journals (`.note62/journals/<id>.json`, ADR 0015) travel with the vault, with lock support off too.
@Suite struct JournalMarkSyncTests {
    private static let webDAVBase = URL(string: "http://fake.test/dav/vault/")!
    private static let folder = "Journal"
    private static let mark = ".note62/journals/\(JournalStore.identifier(for: folder)).json"

    private actor RecordingHistory: SyncHistory {
        private(set) var paths: [String] = []
        func preserve(path: String, data: Data, reason: SyncHistoryReason) async throws { paths.append(path) }
    }

    /// One device: a vault in a temporary folder and an engine over any adapter, without lock support.
    private struct Device {
        let root: URL
        let vault: Vault
        let journals: JournalStore
        let engine: SyncEngine
        let history: RecordingHistory

        func exists(_ path: String) -> Bool { FileManager.default.fileExists(atPath: root.appending(path: path).path) }

        func write(_ path: String, _ text: String) throws {
            try Data(text.utf8).write(to: root.appending(path: path))
        }

        func mark(_ change: (inout JournalSettings) -> Void) throws {
            let folder = JournalMarkSyncTests.folder
            var settings = journals.settings(of: folder) ?? .init(path: folder)
            change(&settings)
            try journals.save(settings)
        }

        var settings: JournalSettings? { journals.settings(of: JournalMarkSyncTests.folder) }

        func remove() { try? FileManager.default.removeItem(at: root) }

        @discardableResult func sync() async throws -> SyncReport { try await engine.sync() }
    }

    private func device(
        _ name: String, adapter: any SyncAdapter, configure: ((inout SyncOptions) -> Void)? = nil
    ) throws -> Device {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("journals-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        var options = SyncOptions(deviceName: name)
        configure?(&options)
        let vault = try Vault.open(at: root)
        let history = RecordingHistory()
        let engine = SyncEngine(
            local: VaultLocalStore(vault: vault), adapter: adapter, storage: InMemoryStateStorage(), history: history,
            options: options)
        return Device(root: root, vault: vault, journals: JournalStore(vault: vault), engine: engine, history: history)
    }

    private func devices(on server: InMemoryRemoteServer) throws -> (mac: Device, phone: Device) {
        (
            try device("Mac", adapter: InMemorySyncAdapter(server: server)),
            try device("Phone", adapter: InMemorySyncAdapter(server: server))
        )
    }

    private func webDAV(_ server: FakeWebDAVServer) async throws -> WebDAVAdapter {
        let credentials = StaticCredentialProvider(nil)
        let noSleep: @Sendable (TimeInterval) async -> Void = { _ in }
        let profile = try await WebDAVAdapter.probe(
            baseURL: Self.webDAVBase, credentials: credentials, transport: server, sleep: noSleep)
        return WebDAVAdapter(
            baseURL: Self.webDAVBase, credentials: credentials, profile: profile, transport: server, sleep: noSleep)
    }

    enum Backend: String, CaseIterable, Sendable { case inMemory, webDAV, s3, encrypted }

    private func adapters(_ backend: Backend) async throws -> (any SyncAdapter, any SyncAdapter) {
        switch backend {
        case .inMemory:
            let server = InMemoryRemoteServer()
            return (InMemorySyncAdapter(server: server), InMemorySyncAdapter(server: server))
        case .webDAV:
            let server = FakeWebDAVServer()
            return (try await webDAV(server), try await webDAV(server))
        case .s3:
            let server = FakeS3Server(configuration: FakeS3Server.configuration())
            let endpoint = try await S3Endpoint.fake(server)
            return (endpoint.adapter(), endpoint.adapter())
        case .encrypted:
            let server = InMemoryRemoteServer()
            let created = try await createVault(on: server)
            let opened = try await openVault(on: server)
            return (created.adapter, opened.adapter)
        }
    }

    @Test(arguments: Backend.allCases)
    func aMarkIsMadeChangedAndRemovedOnOtherDevices(backend: Backend) async throws {
        let (first, second) = try await adapters(backend)
        let (mac, phone) = (try device("Mac", adapter: first), try device("Phone", adapter: second))
        defer { [mac, phone].forEach { $0.remove() } }
        try mac.write("Note.md", "stays\n")
        try mac.mark { _ in }

        let added = try await mac.sync()
        #expect(added.uploaded.contains(Self.mark))
        try await phone.sync()
        #expect(phone.settings == JournalSettings(path: Self.folder))

        try mac.mark { $0.lockAfter = 300 }
        try await mac.sync()
        try await phone.sync()
        #expect(phone.settings?.lockAfter == 300)

        try phone.journals.remove(Self.folder)
        #expect(try await phone.sync().deletedRemote == [Self.mark])
        try await mac.sync()
        #expect(!mac.exists(Self.mark))
        #expect(!mac.exists(".note62/trash"))
        // A mark is no content of the user: its old versions are not kept.
        #expect(await mac.history.paths.isEmpty)
        #expect(await phone.history.paths.isEmpty)
    }

    @Test func twoChangesOfOneMarkMergeIntoTheMoreCarefulOneWithoutACopy() async throws {
        let server = InMemoryRemoteServer()
        let (mac, phone) = try devices(on: server)
        defer { [mac, phone].forEach { $0.remove() } }
        try mac.mark { $0.agents = true }
        try await mac.sync()
        try await phone.sync()

        try mac.mark {
            $0.lockAfter = 0
            $0.recordPlace = true
        }
        try phone.mark {
            $0.lockAfter = 300
            $0.agents = false
        }
        try await mac.sync()
        let merged = try await phone.sync()
        #expect(merged.conflicts.isEmpty)
        #expect(merged.merged == [Self.mark])
        #expect(merged.failed.isEmpty && merged.deferred.isEmpty)
        try await mac.sync()

        let careful = JournalSettings(path: Self.folder, lockAfter: 0, recordPlace: false, agents: false)
        #expect(mac.settings == careful)
        #expect(phone.settings == careful)
        #expect(await server.paths() == [Self.mark])
    }

    /// The other device deletes the files one by one; each must still find the journal, also when the run breaks off.
    @Test func aJournalDeletedElsewhereComesBackFromTheTrashOfThisDevice() async throws {
        let server = InMemoryRemoteServer()
        let (mac, phone) = try devices(on: server)
        defer { [mac, phone].forEach { $0.remove() } }
        for path in ["a.md", "b.md"] {
            try FileManager.default.createDirectory(
                at: mac.root.appending(path: Self.folder), withIntermediateDirectories: true)
            try mac.write(Self.folder + "/" + path, path)
        }
        try mac.write("Note.md", "stays\n")
        try mac.mark { $0.lockAfter = 300 }
        try await mac.sync()
        try await phone.sync()

        try mac.vault.moveToTrash(Self.folder)
        #expect(try await mac.sync().deletedRemote.last == Self.mark)
        try await phone.sync()
        #expect(phone.settings == nil && !phone.exists(Self.folder + "/a.md"))
        #expect(phone.exists(".trash/.trash-journals"))

        let trash = VaultTrash(vault: phone.vault)
        let item = try #require(try trash.items().first { $0.originalPath == Self.folder + "/a.md" })
        #expect(try trash.restore(item) == Self.folder + "/a.md")
        #expect(phone.settings == JournalSettings(path: Self.folder, lockAfter: 300))
        try await phone.sync()
        try await mac.sync()
        #expect(mac.settings == phone.settings && mac.exists(Self.folder + "/a.md"))

        _ = try trash.emptyAll(try trash.items())
        #expect(!phone.exists(".trash/.trash-journals"))
    }

    @Test func aFolderMarkedOnTwoDevicesOfflineMergesTheSameWay() async throws {
        let server = InMemoryRemoteServer()
        let (mac, phone) = try devices(on: server)
        defer { [mac, phone].forEach { $0.remove() } }
        try mac.mark { $0.agents = true }
        try phone.mark { $0.suggestions = false }
        try await mac.sync()
        let report = try await phone.sync()
        #expect(report.conflicts.isEmpty)
        try await mac.sync()
        #expect(mac.settings == JournalSettings(path: Self.folder, suggestions: false))
        #expect(phone.settings == mac.settings)
        #expect(await server.paths() == [Self.mark])
    }

    @Test(arguments: [FirstSyncMode.useServer, .useThisMac])
    func theChoiceOfOneSideOnTheFirstRunTakesNoMarkAway(mode: FirstSyncMode) async throws {
        let server = InMemoryRemoteServer()
        let mac = try device("Mac", adapter: InMemorySyncAdapter(server: server))
        let phone = try device("Phone", adapter: InMemorySyncAdapter(server: server)) { $0.firstSync = mode }
        defer { [mac, phone].forEach { $0.remove() } }
        try mac.write("Note.md", "from the Mac\n")
        try mac.journals.save(.init(path: "Work"))
        try await mac.sync()
        try phone.write("Note.md", "from the phone\n")
        try phone.mark { _ in }

        try await phone.sync()
        try await mac.sync()

        for device in [mac, phone] {
            #expect(device.journals.marks().journals.map(\.path) == [Self.folder, "Work"], "\(mode)")
        }
    }

    @Test func aServerThatRefusesTheMarksDoesNotFailTheRun() async throws {
        let server = InMemoryRemoteServer()
        let hooks = AdapterHooks()
        hooks.setFault { operation, path in
            operation == "write" && path.hasPrefix(".note62/journals/") ? .refused : nil
        }
        let mac = try device("Mac", adapter: InMemorySyncAdapter(server: server, hooks: hooks))
        defer { mac.remove() }
        try mac.write("Note.md", "hello\n")
        try mac.mark { _ in }

        let report = try await mac.sync()
        #expect(report.failed.isEmpty)
        #expect(report.journalFailures.map(\.path) == [Self.mark] && report.journalsRefused)
        #expect(report.uploaded == ["Note.md"])
        #expect(mac.settings != nil)

        // The server is updated: the next run sends the mark.
        hooks.setFault(nil)
        let later = try await mac.sync()
        #expect(later.uploaded == [Self.mark])
        #expect(later.journalFailures.isEmpty && !later.journalsRefused)
    }

    /// A conversion switches the account to the new place, so it must not leave the marks behind unsaid.
    @Test func aConversionToAPlaceThatRefusesTheMarksFails() async throws {
        let hooks = AdapterHooks()
        hooks.setFault { operation, path in
            operation == "write" && path.hasPrefix(".note62/journals/") ? .refused : nil
        }
        let local = InMemoryLocalStore(clock: TestClock())
        await local.put("Note.md", "hello")
        await local.put(Self.mark, "{}")
        do {
            _ = try await VaultConversion.transfer(
                local: local, destination: InMemorySyncAdapter(server: InMemoryRemoteServer(), hooks: hooks),
                options: SyncOptions(deviceName: "Mac"), storage: InMemoryStateStorage())
            Issue.record("the conversion succeeded without the mark")
        } catch VaultConversion.Failure.transferFailed(let failed) {
            #expect(failed.map(\.path) == [Self.mark])
        }
    }

    @Test func aMarkThatCouldNotBeDownloadedIsAskedForAgain() async throws {
        let server = InMemoryRemoteServer()
        let hooks = AdapterHooks()
        let mac = try device("Mac", adapter: InMemorySyncAdapter(server: server))
        let phone = try device("Phone", adapter: InMemorySyncAdapter(server: server, hooks: hooks))
        defer { [mac, phone].forEach { $0.remove() } }
        try mac.write("Note.md", "hello\n")
        try await mac.sync()
        try await phone.sync()
        try mac.mark { _ in }
        try await mac.sync()

        hooks.setFault { operation, path in
            operation == "read" && path.hasPrefix(".note62/journals/") ? .refused : nil
        }
        let refused = try await phone.sync()
        // The server knows the marks: an update would not help.
        #expect(refused.journalFailures.map(\.path) == [Self.mark] && !refused.journalsRefused)
        #expect(refused.failed.isEmpty)

        hooks.setFault(nil)
        try await phone.sync()
        #expect(phone.settings != nil)
    }

    @Test func onlyPlainJSONFilesDirectlyInTheFolderAreMarks() {
        #expect(JournalPaths.isMark(".note62/journals/0123456789abcdef.json"))
        #expect(!JournalPaths.isMark(".note62/journals/.hidden.json"))
        #expect(!JournalPaths.isMark(".note62/journals/nested/a.json"))
        #expect(!JournalPaths.isMark(".note62/journals/a.txt"))
        #expect(!JournalPaths.isMark(".note62/journals/a b.json"))
        #expect(!JournalPaths.isMark("journals/a.json"))
    }

    @Test func aMarksFolderThatIsALinkStopsTheScan() async throws {
        let server = InMemoryRemoteServer()
        let mac = try device("Mac", adapter: InMemorySyncAdapter(server: server))
        let elsewhere = FileManager.default.temporaryDirectory.appendingPathComponent("elsewhere-\(UUID().uuidString)")
        defer {
            mac.remove()
            try? FileManager.default.removeItem(at: elsewhere)
        }
        try mac.mark { _ in }
        try await mac.sync()
        let folder = mac.root.appending(path: ".note62/journals")
        try FileManager.default.moveItem(at: folder, to: elsewhere)
        try FileManager.default.createSymbolicLink(at: folder, withDestinationURL: elsewhere)

        await #expect(throws: LocalScanError.self) { try await mac.sync() }
        #expect(await server.paths() == [Self.mark])
    }
}
