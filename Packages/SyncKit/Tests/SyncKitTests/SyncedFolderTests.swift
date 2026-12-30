import Foundation
import Testing
import VaultKit

@testable import SyncKit

/// A sync state is used only for the folder it describes (``SyncedFolder``).
@Suite struct SyncedFolderTests {
    /// A place on the disk with vault folders and one state folder, as one device has them.
    private final class Disk {
        let root: URL
        let server = InMemoryRemoteServer()
        /// The app container of iOS, when the test is about it.
        var container: URL?
        var state: URL

        init() throws {
            root = FileManager.default.temporaryDirectory.appendingPathComponent("synckit-\(UUID().uuidString)")
            state = root.appendingPathComponent("support/sync/state-1")
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        }

        deinit { try? FileManager.default.removeItem(at: root) }

        func url(_ path: String) -> URL { root.appendingPathComponent(path) }

        func write(_ text: String, to path: String) throws {
            let file = url(path)
            try FileManager.default.createDirectory(
                at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: file)
        }

        func exists(_ path: String) -> Bool { FileManager.default.fileExists(atPath: url(path).path) }
        func remove(_ path: String) throws { try FileManager.default.removeItem(at: url(path)) }
        func move(_ from: String, to: String) throws { try FileManager.default.moveItem(at: url(from), to: url(to)) }
        func copy(_ from: String, to: String) throws { try FileManager.default.copyItem(at: url(from), to: url(to)) }

        @discardableResult
        func sync(_ folder: String) async throws -> SyncReport {
            let vault = try Vault.open(at: url(folder))
            var options = SyncOptions(deviceName: "Test")
            options.firstSync = .ask
            return try await SyncEngine(
                local: VaultLocalStore(vault: vault), adapter: InMemorySyncAdapter(server: server),
                storage: FileSyncStateStorage(
                    directory: state, folder: SyncedFolder(vault: vault, container: container)),
                options: options
            ).sync()
        }

        /// A synchronized vault with three notes.
        func synchronizedVault(_ folder: String) async throws {
            for name in ["a", "b", "c"] { try write(name, to: "\(folder)/\(name).md") }
            try await sync(folder)
        }

        /// The state is still the one of `folder`: a file deleted there is deleted on the server.
        func expectStateIsUsed(in folder: String) async throws {
            try remove("\(folder)/b.md")
            let report = try await sync(folder)
            #expect(!report.stateWasReset)
            #expect(await server.text("b.md") == nil)
            #expect(await server.text("a.md") == "a")
        }

        func savedState() async throws -> SyncState? {
            try await FileSyncStateStorage(directory: state).loadState()
        }
    }

    @Test func anotherFolderJoinsBothSidesWithoutAQuestion() async throws {
        let disk = try Disk()
        try await disk.synchronizedVault("vault")
        try disk.copy("vault", to: "copy")
        try disk.remove("copy/b.md")
        try disk.write("older", to: "copy/c.md")

        let report = try await disk.sync("copy")
        #expect(report.stateWasReset)
        #expect(report.deletedRemote.isEmpty && report.deletedLocal.isEmpty)
        #expect(disk.exists("copy/b.md"))
        // Different content on both sides is kept twice, not taken for an edit of the synchronized version.
        #expect(report.conflicts.count == 1)

        // From now on it is the folder of the state.
        try await disk.expectStateIsUsed(in: "copy")
    }

    /// The run that finds another folder fails: what it saves must not make the old entries its own.
    @Test func aFailedRunDoesNotTakeTheStateOver() async throws {
        let disk = try Disk()
        try await disk.synchronizedVault("vault")
        try disk.copy("vault", to: "copy")
        try disk.remove("copy/b.md")
        let vault = try Vault.open(at: disk.url("copy"))
        let hooks = AdapterHooks()
        hooks.setFault { operation, _ in operation == "list" ? .networkBefore : nil }
        await #expect(throws: (any Error).self) {
            _ = try await SyncEngine(
                local: VaultLocalStore(vault: vault), adapter: InMemorySyncAdapter(server: disk.server, hooks: hooks),
                storage: FileSyncStateStorage(directory: disk.state, vault: vault),
                options: SyncOptions(deviceName: "Test")
            ).sync()
        }
        try await disk.sync("copy")
        #expect(await disk.server.text("b.md") == "b")
        #expect(disk.exists("copy/b.md"))
    }

    /// A folder put in the place of the synchronized one is another folder.
    @Test func aFolderInTheSamePlaceIsAnotherFolder() async throws {
        let disk = try Disk()
        disk.container = disk.url("container")
        try await disk.synchronizedVault("container/vault")
        try disk.copy("container/vault", to: "backup")
        try disk.remove("backup/b.md")
        try disk.move("container/vault", to: "gone")
        try disk.copy("backup", to: "container/vault")
        #expect(try await disk.sync("container/vault").stateWasReset)
        #expect(await disk.server.text("b.md") == "b")
    }

    @Test func aMovedOrRenamedFolderKeepsItsState() async throws {
        let disk = try Disk()
        try await disk.synchronizedVault("vault")
        try disk.write("", to: "elsewhere/x")
        try disk.move("vault", to: "elsewhere/renamed")
        try await disk.expectStateIsUsed(in: "elsewhere/renamed")
    }

    /// An update of the app on iOS can give its container another path.
    @Test func aMovedContainerKeepsItsStates() async throws {
        let disk = try Disk()
        disk.container = disk.url("container-1")
        disk.state = disk.url("container-1/Library/state")
        try await disk.synchronizedVault("container-1/Documents/vault")
        try disk.move("container-1", to: "container-2")
        disk.container = disk.url("container-2")
        disk.state = disk.url("container-2/Library/state")
        try await disk.expectStateIsUsed(in: "container-2/Documents/vault")
    }

    /// A restore from a backup makes every folder of the container anew, the vault and its state together.
    @Test func aRestoredContainerKeepsItsStates() async throws {
        let disk = try Disk()
        disk.container = disk.url("container-1")
        disk.state = disk.url("container-1/Library/state")
        try await disk.synchronizedVault("container-1/Documents/vault")
        try disk.copy("container-1", to: "container-2")
        disk.container = disk.url("container-2")
        disk.state = disk.url("container-2/Library/state")
        try await disk.expectStateIsUsed(in: "container-2/Documents/vault")
    }

    /// The first run of a version that records the folder: the state from before belongs to the vault that is open.
    @Test func aStateWithoutTheFolderIsUsedAndGetsIt() async throws {
        let disk = try Disk()
        try await disk.synchronizedVault("vault")
        var old = try #require(try await disk.savedState())
        #expect(old.folder != nil)
        old.folder = nil
        try await FileSyncStateStorage(directory: disk.state).saveState(old)
        #expect(try await disk.savedState()?.folder == nil)
        try await disk.expectStateIsUsed(in: "vault")
        #expect(try await disk.savedState()?.folder != nil)
    }

    /// Disks: the number counts only on the same volume, and where numbers do not last the place decides.
    @Test func volumesAreToldApart() async throws {
        let disk = try Disk()
        try disk.write("a", to: "vault/a.md")
        var here = SyncedFolder(vault: try Vault.open(at: disk.url("vault")))
        (here.volume, here.number, here.path) = ("A", 17, "/Volumes/Disk/vault")
        var other = here
        other.path = "/Volumes/Disk 1/renamed"
        #expect(here.isSame(as: other))
        other.volume = "B"
        #expect(!here.isSame(as: other))

        // The volume without lasting numbers.
        here.number = nil
        other = here
        #expect(here.isSame(as: other))
        other.path = "/Volumes/Disk/copy"
        #expect(!here.isSame(as: other))
        other = here
        other.volume = "B"
        #expect(!here.isSame(as: other))
    }
}
