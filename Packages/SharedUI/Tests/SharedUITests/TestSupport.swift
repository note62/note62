import Foundation
import IndexKit
import MarkdownKit
import Observation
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

    /// Removed off the calling thread: a test ends on the main actor, and removing thousands of files there blocks
    /// every other test of the run (and the timeouts they wait with) for seconds.
    deinit {
        let url = url
        DispatchQueue.global(qos: .utility).async { try? FileManager.default.removeItem(at: url) }
    }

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

    /// Writes many small files off the main actor: the suites are `@MainActor`, and creating thousands of
    /// files synchronously there blocks every other test of the run (and its timeouts) for seconds.
    func writeMany(_ count: Int, path: @escaping @Sendable (Int) -> String, text: String = "x") async throws {
        try await OffMain.job { [self] in
            for index in 0..<count { try write(path(index), text) }
        }.value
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

/// Reports (to stderr, `MAINSTALL`) every time the main thread did not answer for two seconds: the suites are
/// `@MainActor`, so one test that keeps the main thread busy delays every other test and its timeouts.
enum MainThreadWatchdog {
    static let start: Void = {
        let thread = Thread {
            while true {
                let sent = Date()
                let answered = DispatchSemaphore(value: 0)
                DispatchQueue.main.async { answered.signal() }
                answered.wait()
                let late = Date().timeIntervalSince(sent)
                if late > 2 {
                    let seconds = String(format: "%.1f", late)
                    let from = String(format: "%.2f", sent.timeIntervalSince1970)
                    FileHandle.standardError.write(Data("MAINSTALL \(seconds) s from \(from)\n".utf8))
                }
                Thread.sleep(forTimeInterval: 0.25)
            }
        }
        thread.qualityOfService = .userInteractive
        thread.start()
    }()
}

/// Waits until `condition` holds (polling the main actor) for `timeout` seconds. Time in which the main actor did
/// not run this loop (other tests keep it busy) does not count: the condition could not be seen during it, and a
/// change that happened meanwhile is seen right after.
@MainActor
func eventually(timeout: Double = 20, _ condition: @MainActor () -> Bool) async -> Bool {
    _ = MainThreadWatchdog.start
    let step = 0.03
    var waited = 0.0
    while waited < timeout {
        if condition() { return true }
        if Task.isCancelled { return false }
        let before = Date()
        try? await Task.sleep(for: .milliseconds(30))
        // A stall counts for at most a step, so only responsive time uses up the timeout.
        waited += min(Date().timeIntervalSince(before), step * 2)
    }
    return condition()
}

/// Waits until `condition` holds without polling: it is checked again each time something that `watch` reads
/// changes (Observation), so the wait ends on the change itself and cannot miss a state that is replaced soon after.
/// Returns `false` when `timeout` passes or the task is cancelled first, so a test can fail with a message
/// (`#expect(await waitUntil(...), "...")`) instead of hanging until its `.timeLimit`.
@MainActor
@discardableResult
func waitUntil(
    timeout: Duration = .seconds(30), watching watch: @MainActor @escaping () -> Void,
    _ condition: @MainActor () -> Bool
) async -> Bool {
    let deadline = ContinuousClock.now + timeout
    while !condition() {
        if Task.isCancelled || ContinuousClock.now >= deadline { return false }
        let gate = WakeUpGate()
        let timer = Task {
            try? await Task.sleep(until: deadline, clock: .continuous); gate.fire()
        }
        await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                gate.install(continuation)
                // Registered in the same main-actor turn as the check above, so no change falls between them.
                withObservationTracking(watch) { gate.fire() }
            }
        } onCancel: {
            gate.fire()
        }
        timer.cancel()
    }
    return true
}

/// ``waitUntil(timeout:watching:_:)`` with both closures labeled (a call with two trailing closures does not lint).
@MainActor
@discardableResult
func waitUntil(
    timeout: Duration = .seconds(30), watching watch: @MainActor @escaping () -> Void,
    until condition: @MainActor () -> Bool
) async -> Bool {
    await waitUntil(timeout: timeout, watching: watch, condition)
}

/// Resumes one continuation, once, whichever of a change, the timeout or the cancellation comes first.
private final class WakeUpGate: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Void, Never>?
    private var fired = false

    func install(_ continuation: CheckedContinuation<Void, Never>) {
        let resumeNow = lock.withLock { () -> Bool in
            if fired { return true }
            self.continuation = continuation
            return false
        }
        if resumeNow { continuation.resume() }
    }

    func fire() {
        let pending = lock.withLock { () -> CheckedContinuation<Void, Never>? in
            fired = true
            defer { continuation = nil }
            return continuation
        }
        pending?.resume()
    }
}

/// A note writer that fails the first `failures` times and then stores through the vault; it counts the attempts.
final class FlakyWriter: @unchecked Sendable {
    struct Failure: Error {}

    private let lock = NSLock()
    private var remaining: Int
    private var count = 0
    private let vault: Vault
    private let path: String

    init(vault: Vault, path: String, failures: Int) {
        self.vault = vault
        self.path = path
        remaining = failures
    }

    var attempts: Int { lock.withLock { count } }

    /// From now on the writes succeed.
    func recover() { lock.withLock { remaining = 0 } }

    func write(_ text: String) throws -> String {
        let fail = lock.withLock {
            count += 1
            guard remaining > 0 else { return false }
            remaining -= 1
            return true
        }
        if fail { throw Failure() }
        return try vault.writeNote(text, to: path)
    }
}

@MainActor
func makeSession(_ folder: TempFolder) async throws -> VaultSession {
    let vault = try Vault.open(at: folder.url)
    let session = VaultSession(vault: vault, watcherBackend: .polling(interval: 0.1))
    await session.start()
    return session
}

/// The path of the quick note a vault without the role gets (the default name of the language of the app, Inbox).
var defaultDeskNote: String { "Inbox/" + CaptureDesk.defaultNoteName() }

@MainActor func rowIDs(_ session: VaultSession) -> [String] { session.rows.map(\.id) }

/// `text` as an open note shows it and its first save after an edit writes it: with the random stable ID the note
/// took when it was opened (docs/02, "Stable note ID"). Compared with `==`, any such ID matches.
func withID(_ text: String) -> WithNewID { WithNewID(text: text) }

/// The expected text of a note that has a stable ID the app chose (``withID(_:)``).
struct WithNewID: CustomStringConvertible {
    let text: String
    var description: String { "<id>\n" + text }

    static func == (lhs: String, rhs: WithNewID) -> Bool { withoutNewID(lhs) == rhs.text }
    static func == (lhs: String?, rhs: WithNewID) -> Bool { lhs.map { $0 == rhs } ?? false }
}

/// The UTF-16 length of the frontmatter a note without one gets with its ID (``withID(_:)``).
let newIDFrontmatterLength = ("---\nid: \(UUID().uuidString.lowercased())\n---\n" as NSString).length

/// The text of a note the app created, without the stable ID it got at the creation (docs/02, "Stable note ID").
/// A note without a valid ID comes back marked, so a comparison with the expected text fails.
func withoutNewID(_ text: String) -> String {
    guard case .valid(let id) = NoteIdentity.state(in: text), UUID(uuidString: id) != nil else {
        return "<no id>\n" + text
    }
    let line = "id: \(id)\n"
    if text.hasPrefix("---\n" + line + "---\n") { return String(text.dropFirst(("---\n" + line + "---\n").count)) }
    return text.replacingOccurrences(of: line, with: "")
}
