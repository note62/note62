import Foundation
import Testing
import VaultKit

@testable import SyncKit

/// A second device that joins a vault the server already holds does not carry its starter files to it (#976).
@Suite struct StarterFilesSyncTests {
    private let welcome = "# Welcome\n\nThis is a sample note.\n"

    /// The first device owns a vault with notes; the second one is new and has written its welcome note.
    private func joiningDevice() async throws -> (first: TestDevice, second: TestDevice) {
        let server = InMemoryRemoteServer()
        let clock = TestClock()
        let first = TestDevice("first", server: server, clock: clock)
        await first.local.put("Projects/plan.md", "# Plan\n")
        try await first.sync()
        let second = TestDevice("second", server: server, clock: clock)
        await second.local.put("Welcome.md", welcome)
        await second.local.recordStarterFile("Welcome.md")
        return (first, second)
    }

    @Test func anUntouchedStarterFileIsNotUploadedToAServerThatHoldsFiles() async throws {
        let (first, second) = try await joiningDevice()

        let report = try await second.sync()

        #expect(report.removedStarterFiles == ["Welcome.md"])
        #expect(await second.local.data("Welcome.md") == nil)
        #expect(await second.local.hasTrashed("Welcome.md"))
        #expect(await second.local.text("Projects/plan.md") == "# Plan\n")
        try await first.sync()
        #expect(await first.local.data("Welcome.md") == nil)
        // The record is spent.
        #expect(await second.local.starterFiles().isEmpty)
    }

    @Test func theEncryptedVaultJoinBehavesTheSame() async throws {
        let server = InMemoryRemoteServer()
        let clock = TestClock()
        let created = try await createVault(on: server)
        let mac = TestDevice("Mac", clock: clock, encrypted: created.adapter)
        await mac.edit("Projects/plan.md", "# Plan\n")
        try await mac.sync()
        let opened = try await openVault(on: server)
        let joining = TestDevice("Second", clock: clock, encrypted: opened.adapter)
        await joining.local.put("Welcome.md", welcome)
        await joining.local.recordStarterFile("Welcome.md")

        let report = try await joining.sync()

        #expect(report.removedStarterFiles == ["Welcome.md"])
        #expect(report.downloaded == ["Projects/plan.md"])
        try await mac.sync()
        #expect(await mac.local.data("Welcome.md") == nil)
    }

    @Test func aChangedStarterFileIsANote() async throws {
        let (first, second) = try await joiningDevice()
        await second.edit("Welcome.md", welcome + "My own line.\n")

        let report = try await second.sync()

        #expect(report.removedStarterFiles.isEmpty)
        #expect(report.uploaded == ["Welcome.md"])
        try await first.sync()
        #expect(await first.local.text("Welcome.md") == welcome + "My own line.\n")
    }

    @Test func aMovedStarterFileIsANote() async throws {
        let (_, second) = try await joiningDevice()
        let data = try #require(await second.local.data("Welcome.md"))
        await second.local.remove("Welcome.md")
        await second.local.put("Mine/Hello.md", data)

        let report = try await second.sync()

        #expect(report.removedStarterFiles.isEmpty)
        #expect(report.uploaded == ["Mine/Hello.md"])
    }

    @Test func aStarterFileGoesUpToAnEmptyServer() async throws {
        let server = InMemoryRemoteServer()
        let device = TestDevice("only", server: server, clock: TestClock())
        await device.local.put("Welcome.md", welcome)
        await device.local.recordStarterFile("Welcome.md")

        let report = try await device.sync()

        #expect(report.removedStarterFiles.isEmpty)
        #expect(report.uploaded == ["Welcome.md"])
        #expect(await device.local.starterFiles().isEmpty)
    }

    @Test func onlyTheFirstRunDecides() async throws {
        let server = InMemoryRemoteServer()
        let clock = TestClock()
        let device = TestDevice("only", server: server, clock: clock)
        await device.local.put("Welcome.md", welcome)
        try await device.sync()
        // Recorded after the first run (it is no longer one): the file stays, whatever the server holds.
        await device.local.recordStarterFile("Welcome.md")
        let other = TestDevice("other", server: server, clock: clock)
        await other.local.put("Note.md", "# Note\n")
        try await other.sync()

        let report = try await device.sync()

        #expect(report.removedStarterFiles.isEmpty)
        #expect(await device.local.text("Welcome.md") == welcome)
    }

    @Test func aVaultOnDiskDropsItsUntouchedWelcomeNote() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("starter-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let server = InMemoryRemoteServer()
        await server.put("Projects/plan.md", "# Plan\n")
        let vault = try Vault.open(at: directory)
        try vault.writeNote(welcome, to: "Welcome.md")
        vault.recordStarterFile(path: "Welcome.md", sha256: ContentHash.sha256Hex(Data(welcome.utf8)))
        let engine = SyncEngine(
            local: VaultLocalStore(vault: vault), adapter: InMemorySyncAdapter(server: server),
            storage: InMemoryStateStorage(), options: SyncOptions(deviceName: "Mac"))

        let report = try await engine.sync()

        #expect(report.removedStarterFiles == ["Welcome.md"])
        #expect(!FileManager.default.fileExists(atPath: directory.appendingPathComponent("Welcome.md").path))
        #expect(FileManager.default.fileExists(atPath: directory.appendingPathComponent("Projects/plan.md").path))
        #expect(await server.paths() == ["Projects/plan.md"])
        #expect(vault.starterFiles().isEmpty)
    }

    @Test func aRecordFromAFailedFirstRunWaitsForTheNextOne() async throws {
        let (_, second) = try await joiningDevice()
        second.hooks.setFault { operation, _ in operation == "list" ? .networkBefore : nil }
        await #expect(throws: (any Error).self) { _ = try await second.sync() }
        #expect(await second.local.starterFiles().count == 1)

        second.hooks.setFault { _, _ in nil }
        let report = try await second.sync()

        #expect(report.removedStarterFiles == ["Welcome.md"])
    }
}
