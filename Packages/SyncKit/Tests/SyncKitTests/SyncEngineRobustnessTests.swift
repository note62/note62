import Foundation
import Testing
import VaultKit

@testable import SyncKit

/// Names that differ only in letter case, emptied local folders, refused files and base contents.
@Suite struct SyncEngineRobustnessTests {
    let server = InMemoryRemoteServer()
    let clock = TestClock()

    private func device(_ name: String) -> TestDevice {
        TestDevice(name, server: server, clock: clock)
    }

    private func visibleNames(_ directory: URL) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: directory.path).filter { !$0.hasPrefix(".") }.sorted()
    }

    private func temporaryVault() throws -> (directory: URL, store: VaultLocalStore) {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("case-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return (directory, VaultLocalStore(vault: try Vault.open(at: directory)))
    }

    // MARK: Names that differ only in letter case

    @Test func renameThatOnlyChangesTheCaseOnTheServerRenamesTheLocalFile() async throws {
        let (directory, store) = try temporaryVault()
        defer { try? FileManager.default.removeItem(at: directory) }
        let engine = SyncEngine(
            local: store, adapter: InMemorySyncAdapter(server: server), storage: InMemoryStateStorage(),
            options: SyncOptions(deviceName: "Mac"), clock: { [clock] in clock.now })
        #expect(try await store.write(Data("one\n".utf8), to: "a.md", expectedHash: nil))
        clock.advance(by: 10)
        try await engine.sync()
        _ = try await InMemorySyncAdapter(server: server).move(from: "a.md", to: "A.md")  // another device renames

        clock.advance(by: 10)
        let report = try await engine.sync()
        #expect(report.moved == [.init(from: "a.md", to: "A.md")])
        #expect(report.deletedLocal.isEmpty && report.deletedRemote.isEmpty && report.downloaded.isEmpty)
        for _ in 0..<2 {
            clock.advance(by: 10)
            try await engine.sync()
            #expect(await server.paths() == ["A.md"])
            #expect(try visibleNames(directory) == ["A.md"])
        }
    }

    @Test func renameThatOnlyChangesTheCaseLocallyRenamesTheServerFile() async throws {
        let (directory, store) = try temporaryVault()
        defer { try? FileManager.default.removeItem(at: directory) }
        let engine = SyncEngine(
            local: store, adapter: InMemorySyncAdapter(server: server), storage: InMemoryStateStorage(),
            options: SyncOptions(deviceName: "Mac"), clock: { [clock] in clock.now })
        #expect(try await store.write(Data("one\n".utf8), to: "a.md", expectedHash: nil))
        clock.advance(by: 10)
        try await engine.sync()
        try await store.move(from: "a.md", to: "A.md")

        clock.advance(by: 10)
        let report = try await engine.sync()
        #expect(report.moved == [.init(from: "a.md", to: "A.md")])
        #expect(await server.paths() == ["A.md"])
        clock.advance(by: 10)
        #expect(try await engine.sync().madeNoChanges)
        #expect(await server.paths() == ["A.md"])
        #expect(try visibleNames(directory) == ["A.md"])
    }

    @Test func serverWithTwoSpellingsOfOneNameIsLeftAloneAndReported() async throws {
        await server.put("Note.md", "upper\n")
        await server.put("note.md", "lower\n")
        let mac = device("Mac")
        let report = try await mac.sync()
        #expect(report.collisions == [["Note.md", "note.md"]])
        #expect(report.downloaded.isEmpty && report.deletedRemote.isEmpty && report.deletedLocal.isEmpty)
        #expect(await mac.local.paths().isEmpty)
        #expect(await server.paths() == ["Note.md", "note.md"])
    }

    // MARK: Emptied local folder

    @Test func emptyLocalScanDoesNotDeleteTheServer() async throws {
        let mac = device("Mac")
        for index in 0..<12 { await mac.edit("n\(index).md", "note \(index)\n") }
        try await mac.sync()
        let emptied = SyncEngine(
            local: InMemoryLocalStore(clock: clock), adapter: InMemorySyncAdapter(server: server),
            storage: mac.storage, options: SyncOptions(deviceName: "Mac"), clock: { [clock] in clock.now })
        await #expect(throws: SyncError.suspiciousLocalDeletion(missing: 12, known: 12)) { try await emptied.sync() }
        #expect(await server.paths().count == 12)
        let confirmed = SyncEngine(
            local: InMemoryLocalStore(clock: clock), adapter: InMemorySyncAdapter(server: server),
            storage: mac.storage, options: SyncOptions(deviceName: "Mac", allowMassLocalDeletion: true),
            clock: { [clock] in clock.now })
        #expect(try await confirmed.sync().deletedRemote.count == 12)
    }

    @Test func renamingManyFilesIsNotAMassDeletion() async throws {
        let mac = device("Mac")
        for index in 0..<12 { await mac.edit("old/n\(index).md", "note \(index)\n") }
        try await mac.sync()
        for index in 0..<12 {
            await mac.local.remove("old/n\(index).md")
            await mac.edit("new/n\(index).md", "note \(index)\n")
        }
        let report = try await mac.sync()
        #expect(report.moved.count == 12)
    }

    // MARK: One refused file does not stop the run

    private struct RefusingAdapter: SyncAdapter {
        let base: InMemorySyncAdapter
        var identifier: String { base.identifier }
        var capabilities: SyncCapabilities { base.capabilities }
        func list(since token: String?) async throws -> RemoteListing { try await base.list(since: token) }
        func stat(_ path: String) async throws -> RemoteFileInfo? { try await base.stat(path) }
        func read(_ path: String) async throws -> RemoteFile { try await base.read(path) }
        func write(_ path: String, data: Data, condition: WriteCondition) async throws -> RemoteFileInfo {
            if path == "locked.md" { throw SyncAdapterError.rejected("PUT: HTTP 423") }
            return try await base.write(path, data: data, condition: condition)
        }
        func move(from source: String, to destination: String) async throws -> RemoteFileInfo {
            try await base.move(from: source, to: destination)
        }
        func delete(_ path: String, ifVersion version: String?) async throws {
            try await base.delete(path, ifVersion: version)
        }
    }

    @Test func fileTheServerRefusesIsReportedAndTheRunGoesOn() async throws {
        let local = InMemoryLocalStore(clock: clock)
        await local.put("a.md", "a\n")
        await local.put("locked.md", "locked\n")
        await local.put("z.md", "z\n")
        let engine = SyncEngine(
            local: local, adapter: RefusingAdapter(base: InMemorySyncAdapter(server: server)),
            storage: InMemoryStateStorage(), options: SyncOptions(deviceName: "Mac"), clock: { [clock] in clock.now })
        clock.advance(by: 10)
        let report = try await engine.sync()
        #expect(report.uploaded.sorted() == ["a.md", "z.md"])
        #expect(report.failed.map(\.path) == ["locked.md"])
    }

    // MARK: The base content of an adopted remote version

    @Test func mergeKeepsTheBaseContentOfTheRemoteVersionWhenTheUploadIsInterrupted() async throws {
        let mac = device("Mac")
        let phone = device("Phone")
        await mac.edit("a.md", "1\n2\n3\n")
        try await mac.sync()
        try await phone.sync()
        await mac.edit("a.md", "MAC\n2\n3\n")
        await phone.edit("a.md", "1\n2\nPHONE\n")
        try await mac.sync()
        phone.hooks.setFault { operation, _ in operation == "write" ? .networkBefore : nil }
        await #expect(throws: SyncAdapterError.self) { try await phone.sync() }
        let remoteHash = ContentHash.sha256Hex(Data("MAC\n2\n3\n".utf8))
        let baseContent = try await phone.storage.baseContent(hash: remoteHash)
        #expect(baseContent != nil)
    }
}
