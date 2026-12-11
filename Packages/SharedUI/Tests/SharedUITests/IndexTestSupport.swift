import EditorKit
import Foundation
import VaultKit

@testable import SharedUI

/// A session with the search index in a temporary folder next to `folder`.
@MainActor
func makeIndexedSession(_ folder: TempFolder, recents: (any NoteRecentsStore)? = nil) async throws -> VaultSession {
    // Its own notification center: tests post day changes, which must not reach the other sessions of the run.
    let vault = try Vault.open(at: folder.url)
    let indexFolder = folder.url.deletingLastPathComponent().appendingPathComponent("index-" + UUID().uuidString)
    let session = VaultSession(
        vault: vault, watcherBackend: .polling(interval: 0.1), indexLocation: .directory(indexFolder),
        recentsStore: recents, dayNotifications: NotificationCenter())
    await session.start()
    await session.waitForIndex()
    return session
}

@MainActor
final class MemoryRecentsStore: NoteRecentsStore {
    var stored: [UUID: [String]] = [:]
    func load(vault: UUID) -> [String] { stored[vault] ?? [] }
    func save(_ paths: [String], vault: UUID) { stored[vault] = paths }
}

/// An editor buffer that remembers what was revealed.
@MainActor
final class RecordingBuffer: EditorBuffer {
    var text = ""
    var revealed: [NSRange] = []

    func replace(_ range: NSRange, with replacement: String) {}
    func load(_ text: String) { self.text = text }
    func reveal(_ range: NSRange) { revealed.append(range) }
}
