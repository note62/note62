import Foundation
import VaultKit

@testable import SharedUI

/// A temporary folder that is removed when the test ends.
final class TempFolder: @unchecked Sendable {
    let url: URL

    init() throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("note62-sharedui-tests")
        url = base.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }

    deinit { try? FileManager.default.removeItem(at: url) }

    func write(_ path: String, _ text: String = "text\n") throws {
        let file = url.appendingPathComponent(path)
        try FileManager.default.createDirectory(
            at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: file)
    }

    func writeBytes(_ path: String, _ bytes: [UInt8]) throws {
        let file = url.appendingPathComponent(path)
        try FileManager.default.createDirectory(
            at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(bytes).write(to: file)
    }

    func remove(_ path: String) throws {
        try FileManager.default.removeItem(at: url.appendingPathComponent(path))
    }

    func move(_ from: String, _ to: String) throws {
        try FileManager.default.moveItem(
            at: url.appendingPathComponent(from), to: url.appendingPathComponent(to))
    }

    func exists(_ path: String) -> Bool {
        FileManager.default.fileExists(atPath: url.appendingPathComponent(path).path)
    }
}

/// Waits until `condition` holds (polling the main actor), at most `timeout` seconds.
@MainActor
func eventually(timeout: Double = 40, _ condition: @MainActor () -> Bool) async -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
        if condition() { return true }
        try? await Task.sleep(for: .milliseconds(30))
    }
    return condition()
}

@MainActor
func makeSession(_ folder: TempFolder) async throws -> VaultSession {
    let vault = try Vault.open(at: folder.url)
    let session = VaultSession(vault: vault, watcherBackend: .polling(interval: 0.1))
    await session.start()
    return session
}

@MainActor func rowIDs(_ session: VaultSession) -> [String] { session.rows.map(\.id) }
