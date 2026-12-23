import Foundation
import Testing
import VaultKit

@testable import SyncKit

/// A simulated file source: the files of the set are dataless, downloads are only noted.
final class SimulatedCloud: CloudFileSource, @unchecked Sendable {
    private let lock = NSLock()
    private var evicted: Set<String> = []
    private var requests: [String] = []

    func evict(_ name: String) { lock.withLock { _ = evicted.insert(name) } }
    func restore(_ name: String) { lock.withLock { _ = evicted.remove(name) } }
    var requested: Set<String> { lock.withLock { Set(requests) } }

    func isDataless(path: String, flags: UInt32) -> Bool {
        lock.withLock { evicted.contains(URL(fileURLWithPath: path).lastPathComponent) }
    }

    func requestDownload(of url: URL) { lock.withLock { requests.append(url.lastPathComponent) } }
}

/// How a file is not here: listed without content, or replaced by an iCloud placeholder.
enum NotDownloaded: CaseIterable, Sendable {
    case dataless, placeholder
}

@Suite struct NotDownloadedSyncTests {
    private struct Device {
        let root: URL
        let cloud: SimulatedCloud
        let engine: SyncEngine

        func url(_ name: String) -> URL { root.appendingPathComponent(name) }

        func write(_ name: String, _ text: String) throws {
            try Data(text.utf8).write(to: url(name), options: .atomic)
        }

        func text(_ name: String) -> String? { try? String(contentsOf: url(name), encoding: .utf8) }

        func evict(_ name: String, _ kind: NotDownloaded) throws {
            switch kind {
            case .dataless: cloud.evict(name)
            case .placeholder:
                try FileManager.default.moveItem(at: url(name), to: url(CloudPlaceholder.name(for: name)))
            }
        }

        func download(_ name: String, _ kind: NotDownloaded) throws {
            switch kind {
            case .dataless: cloud.restore(name)
            case .placeholder:
                try FileManager.default.moveItem(at: url(CloudPlaceholder.name(for: name)), to: url(name))
            }
        }

        func files() throws -> [String] {
            try FileManager.default.contentsOfDirectory(atPath: root.path).filter { $0 != ".note62" }.sorted()
        }
    }

    private func device(_ name: String, _ server: InMemoryRemoteServer) throws -> Device {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("cloud-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let cloud = SimulatedCloud()
        let engine = SyncEngine(
            local: VaultLocalStore(vault: try Vault.open(at: root, cloud: cloud)),
            adapter: InMemorySyncAdapter(server: server), storage: InMemoryStateStorage(),
            options: SyncOptions(deviceName: name))
        return Device(root: root, cloud: cloud, engine: engine)
    }

    private func remove(_ devices: Device...) {
        for device in devices { try? FileManager.default.removeItem(at: device.root) }
    }

    @Test(arguments: NotDownloaded.allCases)
    func aFileThatIsNotDownloadedIsNeitherDeletedNorUploaded(_ kind: NotDownloaded) async throws {
        let server = InMemoryRemoteServer()
        let phone = try device("Phone", server)
        defer { remove(phone) }
        try phone.write("Note.md", "# Note\n")
        try await phone.engine.sync()
        try phone.evict("Note.md", kind)

        let report = try await phone.engine.sync()

        #expect(report.deletedRemote.isEmpty)
        #expect(report.uploaded.isEmpty)
        #expect(report.failed.isEmpty)
        #expect(phone.cloud.requested.isEmpty)
        let other = try device("Other", server)
        defer { remove(other) }
        try await other.engine.sync()
        #expect(other.text("Note.md") == "# Note\n")
        #expect(try other.files() == ["Note.md"])
    }

    @Test(arguments: NotDownloaded.allCases)
    func aChangeOnTheServerAsksForTheDownloadAndArrivesAfterIt(_ kind: NotDownloaded) async throws {
        let server = InMemoryRemoteServer()
        let mac = try device("Mac", server)
        let phone = try device("Phone", server)
        defer { remove(mac, phone) }
        try mac.write("Note.md", "# Note\n")
        try await mac.engine.sync()
        try await phone.engine.sync()
        try phone.evict("Note.md", kind)
        try mac.write("Note.md", "# Note\nmore\n")
        try await mac.engine.sync()

        let waiting = try await phone.engine.sync()

        #expect(waiting.deferred == ["Note.md"])
        #expect(waiting.uploaded.isEmpty && waiting.downloaded.isEmpty)
        #expect(phone.cloud.requested == ["Note.md"])
        try phone.download("Note.md", kind)
        #expect(try await phone.engine.sync().downloaded == ["Note.md"])
        #expect(phone.text("Note.md") == "# Note\nmore\n")
    }

    @Test(arguments: NotDownloaded.allCases)
    func aRenameThatIsNotDownloadedDeletesNothingOnTheServer(_ kind: NotDownloaded) async throws {
        let server = InMemoryRemoteServer()
        let phone = try device("Phone", server)
        defer { remove(phone) }
        try phone.write("Old.md", "# Same\n")
        try await phone.engine.sync()
        try FileManager.default.moveItem(at: phone.url("Old.md"), to: phone.url("New.md"))
        try phone.evict("New.md", kind)

        let report = try await phone.engine.sync()

        #expect(report.deletedRemote.isEmpty)
        #expect(phone.cloud.requested == ["New.md"])
    }

    @Test(arguments: NotDownloaded.allCases)
    func manyFilesThatAreNotDownloadedAreNoMassDeletion(_ kind: NotDownloaded) async throws {
        let server = InMemoryRemoteServer()
        let phone = try device("Phone", server)
        defer { remove(phone) }
        let names = (1...12).map { "Note \($0).md" }
        for name in names { try phone.write(name, "# \(name)\n") }
        try await phone.engine.sync()
        for name in names { try phone.evict(name, kind) }

        let report = try await phone.engine.sync()

        #expect(report.deletedRemote.isEmpty)
        #expect(report.failed.isEmpty)
    }

    @Test(arguments: NotDownloaded.allCases)
    func theReportNamesOnlyWhatIsReallyNotSynchronized(_ kind: NotDownloaded) async throws {
        let server = InMemoryRemoteServer()
        let mac = try device("Mac", server)
        let phone = try device("Phone", server)
        defer { remove(mac, phone) }
        try mac.write("Changed.md", "# Changed\n")
        try mac.write("Deleted.md", "# Deleted\n")
        try mac.write("Same.md", "# Same\n")
        try await mac.engine.sync()
        try await phone.engine.sync()
        try phone.write("New.md", "# Only here\n")
        for name in ["Changed.md", "Deleted.md", "Same.md", "New.md"] { try phone.evict(name, kind) }
        try mac.write("Changed.md", "# Changed\nmore\n")
        try FileManager.default.removeItem(at: mac.url("Deleted.md"))
        try await mac.engine.sync()

        #expect(try await phone.engine.sync().notDownloaded == ["Changed.md", "Deleted.md", "New.md"])

        for name in ["Changed.md", "Deleted.md", "New.md"] { try phone.download(name, kind) }
        #expect(try await phone.engine.sync().notDownloaded.isEmpty)
        #expect(try await phone.engine.sync().notDownloaded.isEmpty)
    }

    /// Only a dataless file has a size and a time of its own to compare.
    @Test func aChangeHereThatTheMetadataShowsIsListed() async throws {
        let server = InMemoryRemoteServer()
        let phone = try device("Phone", server)
        defer { remove(phone) }
        try phone.write("Longer.md", "# A\n")
        try phone.write("Later.md", "# B\n")
        try await phone.engine.sync()
        try phone.write("Longer.md", "# A, edited\n")
        try FileManager.default.setAttributes(
            [.modificationDate: Date().addingTimeInterval(120)], ofItemAtPath: phone.url("Later.md").path)
        for name in ["Longer.md", "Later.md"] { try phone.evict(name, .dataless) }

        let report = try await phone.engine.sync()

        #expect(report.notDownloaded == ["Later.md", "Longer.md"])
        #expect(phone.cloud.requested.isEmpty)
    }

    @Test func anIgnoredSnippetPlaceholderDoesNotStopTheScan() throws {
        let server = InMemoryRemoteServer()
        let phone = try device("Phone", server)
        defer { remove(phone) }
        try FileManager.default.createDirectory(
            at: phone.url(".note62/snippets"), withIntermediateDirectories: true)
        try phone.write(".note62/snippets/.wide.css.icloud", "")

        let scan = SnippetPaths.scan(in: phone.root) { $0.hasSuffix("wide.css") }

        #expect(scan.unreadable.isEmpty)
    }

    @Test func evictedFilesGrownOverTheLimitAreNoMassDeletion() async throws {
        let server = InMemoryRemoteServer()
        let clock = TestClock()
        let mac = TestDevice("Mac", server: server, clock: clock)
        let phone = TestDevice("Phone", server: server, clock: clock) { $0.maximumFileSize = 100 }
        let names = (1...12).map { "Note \($0).md" }
        for name in names { await mac.local.put(name, "small\n") }
        try await mac.sync()
        try await phone.sync()
        for name in names {
            await mac.edit(name, String(repeating: "large\n", count: 50))
            await phone.local.evict(name)
        }
        try await mac.sync()

        let report = try await phone.sync()

        #expect(Set(report.skipped) == Set(names))
        #expect(report.deletedRemote.isEmpty)
    }

    @Test func aSnippetPlaceholderIsAskedForAndStopsTheRun() async throws {
        let server = InMemoryRemoteServer()
        let phone = try device("Phone", server)
        defer { remove(phone) }
        let folder = phone.url(".note62/snippets")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try phone.write(".note62/snippets/.wide.css.icloud", "")

        await #expect(throws: LocalScanError.incomplete(unreadable: [".note62/snippets/wide.css"])) {
            try await phone.engine.sync()
        }
        #expect(phone.cloud.requested == ["wide.css"])
    }

    @Test(arguments: NotDownloaded.allCases, [FirstSyncMode.useThisMac, .useServer])
    func aFirstSyncChoiceKeepsTheFileAndItsServerCopy(_ kind: NotDownloaded, _ mode: FirstSyncMode) async throws {
        let server = InMemoryRemoteServer()
        let mac = try device("Mac", server)
        let phone = try device("Phone", server)
        defer { remove(mac, phone) }
        try mac.write("Note.md", "# Server\n")
        try await mac.engine.sync()
        try phone.write("Note.md", "# Phone\n")
        try phone.evict("Note.md", kind)

        await phone.engine.setFirstSyncMode(.ask)
        await #expect(throws: SyncError.firstSyncNeedsDecision(localFiles: 1, remoteFiles: 1)) {
            try await phone.engine.sync()
        }
        #expect(phone.cloud.requested.isEmpty)
        await phone.engine.setFirstSyncMode(mode)
        let report = try await phone.engine.sync()

        #expect(report.deletedRemote.isEmpty)
        #expect(report.uploaded.isEmpty)
        #expect(report.trashedForServer.isEmpty)
        try phone.download("Note.md", kind)
        #expect(phone.text("Note.md") == "# Phone\n")
        try await mac.engine.sync()
        #expect(mac.text("Note.md") == "# Server\n")
    }
}
