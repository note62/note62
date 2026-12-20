import Foundation
import Testing
import VaultKit

@testable import SyncKit

/// Empty folders travel between devices (#982): two vaults on disk, each with its own engine, against one WebDAV
/// server in the process.
@Suite struct EmptyFolderSyncTests {
    private static let baseURL = URL(string: "http://fake.test/dav/vault/")!

    /// One device: a vault in a temporary folder, synchronized through WebDAV.
    private struct Device {
        let root: URL
        let vault: Vault
        let engine: SyncEngine

        func exists(_ path: String) -> Bool {
            var isFolder: ObjCBool = false
            return FileManager.default.fileExists(
                atPath: root.appendingPathComponent(path).path, isDirectory: &isFolder) && isFolder.boolValue
        }

        func makeFolder(_ path: String) throws {
            try FileManager.default.createDirectory(
                at: root.appendingPathComponent(path), withIntermediateDirectories: true)
        }
    }

    private func device(_ name: String, server: FakeWebDAVServer) async throws -> Device {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("folders-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let vault = try Vault.open(at: root)
        let credentials = StaticCredentialProvider(nil)
        let noSleep: @Sendable (TimeInterval) async -> Void = { _ in }
        let profile = try await WebDAVAdapter.probe(
            baseURL: Self.baseURL, credentials: credentials, transport: server, sleep: noSleep)
        let adapter = WebDAVAdapter(
            baseURL: Self.baseURL, credentials: credentials, profile: profile, transport: server, sleep: noSleep)
        let engine = SyncEngine(
            local: VaultLocalStore(vault: vault), adapter: adapter, storage: InMemoryStateStorage(),
            options: SyncOptions(deviceName: name))
        return Device(root: root, vault: vault, engine: engine)
    }

    @Test func anEmptyFolderCreatedOnOneDeviceAppearsOnTheOther() async throws {
        let server = FakeWebDAVServer()
        let mac = try await device("Mac", server: server)
        let phone = try await device("Phone", server: server)
        defer {
            try? FileManager.default.removeItem(at: mac.root)
            try? FileManager.default.removeItem(at: phone.root)
        }
        try mac.makeFolder("Projects/Empty")

        try await mac.engine.sync()
        try await phone.engine.sync()

        #expect(phone.exists("Projects/Empty"))
    }
}
