import EditorKit
import Foundation
import Testing
import VaultKit

@testable import SharedUI

// Helpers of the data safety scenarios (docs/21-overeni-pred-zkusebnim-provozem.md): what other programs do to the
// files of a vault, and ways to wait for the app to notice without sleeping for a fixed time.

extension TempFolder {
    func absolute(_ path: String) -> URL { url.appendingPathComponent(path) }

    func read(_ path: String) throws -> Data { try Data(contentsOf: absolute(path)) }

    func readText(_ path: String) throws -> String {
        try String(contentsOf: absolute(path), encoding: .utf8)
    }

    /// What most editors do when they save (TextEdit, Vim, VS Code with atomic saves): the new content goes to a
    /// temporary file beside the note, which is then renamed over it. The note never exists half written.
    func replaceByRename(_ path: String, _ bytes: Data) throws {
        let target = absolute(path)
        let temporary = target.deletingLastPathComponent().appendingPathComponent(
            "." + target.lastPathComponent + ".sb-" + UUID().uuidString.prefix(8))
        try bytes.write(to: temporary)
        guard rename(temporary.path, target.path) == 0 else { throw CocoaError(.fileWriteUnknown) }
    }

    func replaceByRename(_ path: String, _ text: String) throws {
        try replaceByRename(path, Data(text.utf8))
    }

    /// What `git checkout` does to a file whose content differs between the branches: the file is removed and
    /// created again (a new inode, no rename over the old one).
    func replaceByUnlinkAndCreate(_ path: String, _ text: String) throws {
        let target = absolute(path)
        try? FileManager.default.removeItem(at: target)
        try FileManager.default.createDirectory(
            at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: target)
    }

    /// Finder's "Replace" and the system's own safe save: the new file replaces the old one through
    /// `FileManager.replaceItemAt`.
    func replaceLikeFinder(_ path: String, _ text: String) throws {
        let target = absolute(path)
        let staging = url.deletingLastPathComponent().appendingPathComponent("staging-" + UUID().uuidString)
        try Data(text.utf8).write(to: staging)
        _ = try FileManager.default.replaceItemAt(target, withItemAt: staging)
    }

    /// Finder's "Duplicate".
    func copy(_ from: String, _ to: String) throws {
        try FileManager.default.copyItem(at: absolute(from), to: absolute(to))
    }

    func makeFolder(_ path: String) throws {
        try FileManager.default.createDirectory(at: absolute(path), withIntermediateDirectories: true)
    }
}

/// Waits until `condition` holds, asking it again and again (it may be asynchronous: a query of the index). Time in
/// which the main actor was busy elsewhere does not count (as in `eventually`).
@MainActor
func eventuallyQuery(timeout: Double = 15, _ condition: @MainActor () async -> Bool) async -> Bool {
    _ = MainThreadWatchdog.start
    let step = 0.03
    var waited = 0.0
    while waited < timeout {
        if await condition() { return true }
        if Task.isCancelled { return false }
        let before = Date()
        try? await Task.sleep(for: .milliseconds(30))
        waited += min(Date().timeIntervalSince(before), step * 2)
    }
    return await condition()
}

/// Reads the batches the watcher reports (`VaultSession.changes()`), to wait for one that concerns a path.
final class ReportedChanges: @unchecked Sendable {
    /// Read by one wait at a time, so nothing else touches it.
    private var iterator: AsyncStream<[VaultChange]>.AsyncIterator

    init(_ stream: AsyncStream<[VaultChange]>) { iterator = stream.makeAsyncIterator() }

    /// Only a report of the path itself counts. A `.rescan` or a report of a folder says nothing about this file: a
    /// polling watcher that recovers from an error reports `.rescan` and may still hold a snapshot without it.
    private static func concerns(_ change: VaultChange, _ path: String) -> Bool {
        if case .changed(let changed) = change { return changed == path }
        return false
    }

    /// Waits for the next batch that reports `path` (the event does not say whether it was created or removed; a
    /// batch of the creation that is still waiting is taken for the removal, and the tree check that follows waits
    /// for the real one). `timeout` is only a guard against a watcher that never reports, shorter than the limit of
    /// the tests, so a missing report is a message and not a time limit.
    func report(of path: String, timeout: Duration = .seconds(15)) async -> Bool {
        let reader = Task { [self] in
            while let batch = await iterator.next() {
                if batch.contains(where: { Self.concerns($0, path) }) { return true }
            }
            return false
        }
        let guardTimer = Task {
            try? await Task.sleep(for: timeout)
            reader.cancel()
        }
        defer { guardTimer.cancel() }
        return await reader.value
    }
}

extension VaultSession {
    /// Waits until the session has seen everything that was done to the folder before this call, and has finished
    /// reading the open note again. A marker file is created (and removed again): the watcher reports changes in
    /// the order they happened, so once the marker is in the tree the earlier changes were handled before it.
    /// This is how a test asserts that something did *not* happen, without waiting for an arbitrary time.
    ///
    /// The marker stays until the watcher has reported it. A scan of the tree that was already going when the marker
    /// was written can show it before that, and a marker removed at once, between two looks of a polling watcher,
    /// would never be reported as removed: the tree would keep it for ever.
    func settle(_ folder: TempFolder) async throws {
        let marker = "Settle marker \(UUID().uuidString).md"
        let reports = ReportedChanges(changes())
        try folder.write(marker, "marker\n")
        #expect(await reports.report(of: marker), "the watcher reported the marker")
        #expect(await eventually { self.root.item(at: marker) != nil }, "the tree shows the marker")
        try folder.remove(marker)
        #expect(await reports.report(of: marker), "the watcher reported its removal")
        #expect(await eventually { self.root.item(at: marker) == nil }, "the tree dropped the marker")
        await noteTask?.value
    }

    /// The paths of the notes in the tree, below `folder` (all when empty).
    func notePaths() -> [String] {
        var result: [String] = []
        func walk(_ item: TreeItem) {
            if item.kind == .note { result.append(item.id) }
            item.children.forEach(walk)
        }
        walk(root)
        return result.sorted()
    }
}

/// A session of the scenarios: a polling watcher (fast and independent of the file system events of the machine
/// the tests run on; `native` takes the watcher of the app, FSEvents) and an autosave that only a test triggers, so nothing is written behind the test's back.
@MainActor
func scenarioSession(
    _ folder: TempFolder, autosave: Duration = .seconds(3600), pollInterval: TimeInterval = 0.05,
    index: Bool = false, native: Bool = false
) async throws -> VaultSession {
    let vault = try Vault.open(at: folder.url)
    let indexFolder = folder.url.deletingLastPathComponent().appendingPathComponent("index-" + UUID().uuidString)
    let session = VaultSession(
        vault: vault, watcherBackend: native ? .automatic : .polling(interval: pollInterval), autosaveDelay: autosave,
        indexLocation: index ? .directory(indexFolder) : .none, dayNotifications: NotificationCenter())
    await session.start()
    if index { await session.waitForIndex() }
    return session
}

/// Opens `path` in the session, attaches a fake text view and returns both.
@MainActor
func openForEditing(_ session: VaultSession, _ path: String) async -> (OpenNote, FakeBuffer)? {
    session.select(path)
    guard await eventually({ session.openNote?.path == path }), let note = session.openNote else { return nil }
    let buffer = FakeBuffer()
    note.editor.attach(buffer)
    return (note, buffer)
}

/// A text view stand-in that behaves like the real one when the app changes the text (a task toggled in a view, a
/// command): the edit lands in the text and the session is told, as `textDidChange` of the text view does.
@MainActor
final class ViewLikeBuffer: EditorBuffer {
    var text = ""
    weak var session: EditorSession?

    func replace(_ range: NSRange, with replacement: String) {
        text = (text as NSString).replacingCharacters(in: range, with: replacement)
    }

    func load(_ text: String) { self.text = text }

    func applyUserEdit(_ edit: TextEdit) {
        replace(edit.range, with: edit.replacement)
        session?.userDidEdit()
    }
}

/// Like `openForEditing`, with a buffer that tells the session about the edits the app makes.
@MainActor
func openLikeTheApp(_ session: VaultSession, _ path: String) async -> (OpenNote, ViewLikeBuffer)? {
    session.select(path)
    guard await eventually({ session.openNote?.path == path }), let note = session.openNote else { return nil }
    let buffer = ViewLikeBuffer()
    buffer.session = note.editor
    note.editor.attach(buffer)
    return (note, buffer)
}
