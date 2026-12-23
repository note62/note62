import Foundation
import Testing
import VaultKit

@testable import SyncKit

/// A drawing is a PNG with its strokes in a chunk of its own (docs/05): a synchronization hands over the bytes as
/// they are, so the other device can edit it.
@Suite struct DrawingSyncTests {
    private static let path = "attachments/Drawing.sketch.png"
    /// A 1×1 PNG.
    private static let png = Data(
        base64Encoded:
            "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==")!

    @Test(arguments: [false, true]) func theBytesOfADrawingSurviveTheSync(encrypted: Bool) async throws {
        let server = InMemoryRemoteServer()
        let first: any SyncAdapter
        let second: any SyncAdapter
        if encrypted {
            first = try await createVault(on: server).adapter
            second = try await openVault(on: server).adapter
        } else {
            first = InMemorySyncAdapter(server: server)
            second = InMemorySyncAdapter(server: server)
        }
        let strokes = Data((0..<200_000).map { UInt8(truncatingIfNeeded: $0 &* 131 &+ $0 >> 8) })
        let file = try #require(DrawingFile.embedding(strokes, in: Self.png))
        let devices = try [first, second].map { adapter in
            let root = FileManager.default.temporaryDirectory.appendingPathComponent("drawing-\(UUID().uuidString)")
            try FileManager.default.createDirectory(
                at: root.appendingPathComponent("attachments"), withIntermediateDirectories: true)
            let engine = SyncEngine(
                local: VaultLocalStore(vault: try Vault.open(at: root)), adapter: adapter,
                storage: InMemoryStateStorage(), history: NoSyncHistory(),
                options: SyncOptions(deviceName: "device"))
            return (root: root, engine: engine)
        }
        defer { devices.forEach { try? FileManager.default.removeItem(at: $0.root) } }
        try file.write(to: devices[0].root.appendingPathComponent(Self.path))
        _ = try await devices[0].engine.sync()
        _ = try await devices[1].engine.sync()
        let received = try Data(contentsOf: devices[1].root.appendingPathComponent(Self.path))
        #expect(received == file)
        #expect(DrawingFile.drawing(in: received) == strokes)
    }
}
