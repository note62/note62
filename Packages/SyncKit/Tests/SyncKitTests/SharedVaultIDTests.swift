import Foundation
import Testing

@testable import SyncKit

/// The shared ID of a vault (#1008): the server's ID wins, a server without one gets the local ID, an encrypted
/// vault has the ID of its header, and the file never takes part in the comparison of files.
struct SharedVaultIDTests {
    private let local = UUID()

    @Test func aServerWithoutAnIDGetsTheLocalOne() async throws {
        let server = InMemoryRemoteServer()
        let adapter = InMemorySyncAdapter(server: server)
        #expect(try await SharedVaultID.resolve(local: local, adapter: adapter) == .published)
        #expect(await server.data(SyncedMetadata.vaultIDFile).flatMap(SharedVaultID.decode) == local)
        // Asked again, the server has it.
        #expect(try await SharedVaultID.resolve(local: local, adapter: adapter) == .same)
    }

    @Test func aServerWithoutExclusiveCreationGetsNoID() async throws {
        let server = InMemoryRemoteServer()
        let adapter = InMemorySyncAdapter(server: server, capabilities: [.serverSideMove])
        #expect(try await SharedVaultID.resolve(local: local, adapter: adapter) == .unshared)
        #expect(await server.data(SyncedMetadata.vaultIDFile) == nil)
        // An ID another way put there (note62d at its start) is still read.
        let other = UUID()
        _ = await server.put(SyncedMetadata.vaultIDFile, SharedVaultID.encode(other))
        #expect(try await SharedVaultID.resolve(local: local, adapter: adapter) == .differs(server: other))
    }

    @Test func theServersIDWinsAndIsNotReplaced() async throws {
        let server = InMemoryRemoteServer()
        let other = UUID()
        let version = await server.put(SyncedMetadata.vaultIDFile, SharedVaultID.encode(other))
        let adapter = InMemorySyncAdapter(server: server)
        #expect(try await SharedVaultID.resolve(local: local, adapter: adapter) == .differs(server: other))
        #expect(await server.version(SyncedMetadata.vaultIDFile) == version)
    }

    @Test func anotherDeviceThatWasFasterWins() async throws {
        let server = InMemoryRemoteServer()
        let other = UUID()
        let hooks = AdapterHooks()
        // The other device writes the file between the `stat` and the write of this one.
        hooks.setInterleave { operation, path in
            guard operation == "write", path == SyncedMetadata.vaultIDFile,
                await server.data(path) == nil
            else { return }
            _ = await server.put(path, SharedVaultID.encode(other))
        }
        let adapter = InMemorySyncAdapter(server: server, hooks: hooks)
        #expect(try await SharedVaultID.resolve(local: local, adapter: adapter) == .differs(server: other))
        #expect(await server.data(SyncedMetadata.vaultIDFile).flatMap(SharedVaultID.decode) == other)
    }

    @Test func aFileWithoutAnIDIsAnErrorAndStays() async throws {
        let server = InMemoryRemoteServer()
        _ = await server.put(SyncedMetadata.vaultIDFile, "nonsense")
        await #expect(throws: SyncAdapterError.self) {
            _ = try await SharedVaultID.resolve(local: local, adapter: InMemorySyncAdapter(server: server))
        }
        #expect(await server.text(SyncedMetadata.vaultIDFile) == "nonsense")
    }

    @Test func anEncryptedVaultHasTheIDOfItsHeader() async throws {
        let server = InMemoryRemoteServer()
        let created = try await createVault(on: server)
        let opened = try await openVault(on: server)
        let first = try await SharedVaultID.resolve(local: local, adapter: created.adapter)
        let second = try await SharedVaultID.resolve(local: UUID(), adapter: opened.adapter)
        guard case .differs(let id) = first else {
            Issue.record("expected the header's ID, got \(first)")
            return
        }
        #expect(second == .differs(server: id))
        #expect(id == SharedVaultID.id(ofHeaderVaultID: created.adapter.headerVaultID))
        #expect(try await SharedVaultID.resolve(local: id, adapter: created.adapter) == .same)
        // Nothing is written next to the header.
        #expect(await server.data(SyncedMetadata.vaultIDFile) == nil)
    }

    @Test func theIDOfAHeaderIsItsSixteenBytes() {
        let bytes = Data((0..<16).map { UInt8($0) })
        let id = SharedVaultID.id(ofHeaderVaultID: Base64URL.encode(bytes))
        #expect(id == UUID(uuidString: "00010203-0405-0607-0809-0A0B0C0D0E0F"))
        #expect(SharedVaultID.id(ofHeaderVaultID: "ABCDEF01-2345-6789-ABCD-EF0123456789") != nil)
        #expect(SharedVaultID.id(ofHeaderVaultID: Base64URL.encode(Data(count: 8))) == nil)
        #expect(SharedVaultID.id(ofHeaderVaultID: "not base64!") == nil)
    }

    @Test func theFileRoundTrips() {
        let id = UUID()
        #expect(SharedVaultID.decode(SharedVaultID.encode(id)) == id)
        #expect(SharedVaultID.decode(Data("{\"vaultID\":\"x\"}".utf8)) == nil)
    }
}

/// The engine and the file of the shared ID.
struct SharedVaultIDEngineTests {
    /// A store with a change token, so that a file left out of a run would show as a token held back.
    private let tokens: SyncCapabilities = [.conditionalWrite, .changeToken]

    @Test func theEngineWritesTheIDOnceAndNeverSynchronizesTheFile() async throws {
        let server = InMemoryRemoteServer()
        let clock = TestClock()
        let id = UUID()
        let mac = TestDevice("mac", server: server, clock: clock, capabilities: tokens, options: { $0.vaultID = id })
        await mac.local.put("a.md", "a")
        try await mac.sync()
        #expect(await mac.engine.sharedVaultID == .published)
        #expect(await server.data(SyncedMetadata.vaultIDFile).flatMap(SharedVaultID.decode) == id)

        // A device with another ID: the file is neither downloaded nor counted, the change token moves on, and the
        // engine knows the server's ID.
        let phone = TestDevice(
            "phone", server: server, clock: clock, capabilities: tokens, options: { $0.vaultID = UUID() })
        let report = try await phone.sync()
        #expect(report.failed.isEmpty)
        #expect(await phone.local.paths() == ["a.md"])
        #expect(await phone.engine.sharedVaultID == .differs(server: id))
        #expect(await phone.engine.remoteToken != nil)
        // Later runs neither upload nor delete it.
        try await phone.sync()
        try await mac.sync()
        #expect(await server.data(SyncedMetadata.vaultIDFile).flatMap(SharedVaultID.decode) == id)
    }

    @Test func withoutAnIDTheEngineLeavesTheServerAlone() async throws {
        let server = InMemoryRemoteServer()
        let device = TestDevice("mac", server: server, clock: TestClock(), capabilities: tokens)
        await device.local.put("a.md", "a")
        try await device.sync()
        #expect(await device.engine.sharedVaultID == nil)
        #expect(await server.paths() == ["a.md"])
        #expect(await device.engine.remoteToken != nil, "control")
    }

    @Test func aServerThatCannotTellTheIDDoesNotFailTheRun() async throws {
        let server = InMemoryRemoteServer()
        _ = await server.put(SyncedMetadata.vaultIDFile, "nonsense")
        let device = TestDevice(
            "mac", server: server, clock: TestClock(), capabilities: tokens, options: { $0.vaultID = UUID() })
        let report = try await device.sync()
        #expect(report.failed.isEmpty)
        #expect(await device.engine.sharedVaultID == nil)
        #expect(await device.engine.remoteToken != nil)
    }
}
