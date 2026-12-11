import EditorKit
import Foundation
import Observation
import VaultKit

/// Whether the text of the note is on disk.
public enum SaveStatus: Equatable, Sendable {
    case saved
    case unsaved
    case saving
    /// The last write failed (the message is for display); the save is tried again.
    case failed(String)
}

/// The view model of the note that is open in the editor: the `EditorSession`, the writes to disk through
/// `VaultKit` and what to do when the file changes on disk (docs/03). The text of the editor is the truth
/// while it has unsaved changes; the disk wins otherwise.
@MainActor
@Observable
public final class OpenNote {
    public let path: String
    public let editor: EditorSession
    /// The text as the editor has it now, for the preview.
    public private(set) var text: String
    public private(set) var status: SaveStatus = .saved
    /// Set while the file on disk and the editor disagree and the user has to choose.
    public private(set) var conflict: ExternalConflict?

    /// Stores the text of the note and returns what was written (normalized). Plain notes go through `Vault`;
    /// a locked note encrypts first (docs/16), so its text never reaches the disk as plain text.
    public typealias Writer = @Sendable (String) throws -> String

    @ObservationIgnored private let writer: Writer
    @ObservationIgnored private let vault: Vault
    /// Whether the text goes to the disk as it is (a locked note is encrypted, so it never gets a plain copy).
    @ObservationIgnored private let isPlain: Bool
    /// Writes of one note never overlap, and a write at closing waits for the ones that started before.
    @ObservationIgnored private let queue = SerialWriter()
    /// What the writes stored (normalized) and the watcher has not reported back yet: such a report is no change.
    /// An entry is dropped when it is reported (and every older one with it), and all of them when something else is
    /// reported, so a write that comes back later (another app restores an older version) is a real change.
    @ObservationIgnored private var pendingEchoes: [String] = []
    @ObservationIgnored private var closed = false
    /// TEMPORARY diagnostics of the flaky test (removed before the PR is final).
    @ObservationIgnored public var debugLog: [String] = []

    public init(
        vault: Vault, path: String, text: String, autosaveDelay: Duration = .seconds(1),
        maxDelay: Duration = .seconds(10), writer: Writer? = nil
    ) {
        self.writer = writer ?? { text in try vault.writeNote(text, to: path) }
        self.vault = vault
        isPlain = writer == nil
        self.path = path
        self.text = text
        editor = EditorSession(text: text, autosaveDelay: autosaveDelay, maxDelay: maxDelay)
        editor.onEvent = { [weak self] event in self?.handle(event) }
        editor.onTextChange = { [weak self] in
            guard let self else { return }
            self.text = self.editor.text
        }
    }

    public var isDirty: Bool { editor.isDirty }

    /// The 0-based line the caret is on.
    public var caretLine: Int {
        let end = min(editor.selection.location, (editor.text as NSString).length)
        return editor.text.utf16.prefix(end).reduce(0) { $1 == 10 ? $0 + 1 : $0 }
    }

    // MARK: Saving

    private func handle(_ event: EditorEvent) {
        switch event {
        case .dirtyChanged(let dirty):
            if dirty {
                status = .unsaved
            } else if status != .saving {
                status = .saved
            }
        case .saveRequested(let request):
            save(request)
        case .conflictDetected(let found):
            conflict = found
        case .externalChangeMerged:
            break
        }
    }

    private func save(_ request: SaveRequest) {
        status = .saving
        // The echo is expected before the write starts: the watcher can report the file, and the session can read
        // it, while this write is still waiting for its result to come back to the main thread. The text that is
        // stored is the normalized request, so it is known now.
        let predicted = NoteText.normalized(request.text)
        debugLog.append("save \(predicted.debugDescription) echoes \(pendingEchoes.count)")
        expectEcho(of: predicted)
        let writer = writer
        // The write is queued right here, not from a task that starts later: a closing write (`flushNow`) waits
        // for the queue and must find every older write in it, or the older text would land after the newer one.
        queue.async { [weak self] in
            let result: Result<String, WriteFailure>
            do {
                result = .success(try writer(request.text))
            } catch {
                result = .failure(WriteFailure(message: NoteFailure(error).message))
            }
            // Back on the main thread without the task pool: it may be busy when the writes are not.
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.saved(request, result) } }
        }
    }

    private func saved(_ request: SaveRequest, _ result: Result<String, WriteFailure>) {
        debugLog.append("saved \(request.text.debugDescription) ok \(!{ if case .failure = result { true } else { false } }())")
        switch result {
        case .success(let written):
            // Already expected (see `save`); only a writer that stores something else adds an entry.
            if written != NoteText.normalized(request.text) { expectEcho(of: written) }
            editor.didSave(request)
            status = editor.isDirty ? .unsaved : .saved
        case .failure(let failure):
            // Nothing was stored, so there is no echo to wait for.
            if let index = pendingEchoes.lastIndex(of: NoteText.normalized(request.text)) {
                pendingEchoes.remove(at: index)
            }
            editor.saveFailed(request)
            status = .failed(failure.message)
        }
    }

    /// Writes the text of the editor to `Name (local copy).md` (a number is added when it exists).
    private func saveLocalCopy() -> Bool {
        let stem = (path as NSString).deletingPathExtension
        let data = Data(NoteText.normalized(editor.text).utf8)
        for number in 1..<100 {
            let copy = stem + (number == 1 ? " (local copy)" : " (local copy \(number))") + ".md"
            do {
                try vault.createFile(data, at: copy)
                return true
            } catch VaultError.alreadyExists {
                continue
            } catch {
                return false
            }
        }
        return false
    }

    private func expectEcho(of written: String) {
        pendingEchoes.append(written)
        if pendingEchoes.count > 8 { pendingEchoes.removeFirst() }
    }

    /// ⌘S: writes the unsaved changes now (without waiting for the debounce).
    public func saveNow() {
        editor.flush()
    }

    /// Writes unsaved changes on the calling thread (closing a note, quitting the app): nothing may be lost
    /// when the process ends right after. A conflict that is not settled keeps the file as it is.
    public func flushNow() {
        guard editor.isDirty, editor.conflict == nil else { return }
        let text = editor.text
        let writer = writer
        do {
            let written = try queue.sync { try writer(text) }
            expectEcho(of: written)
            status = .saved
            editor.didWriteDirectly(text)
        } catch {
            status = .failed(NoteFailure(error).message)
        }
    }

    /// The note is closed: unsaved changes are written (with an unsettled conflict they go to a local copy), the
    /// session lets go of the callbacks. Returns `false` when the write failed (the disk is full, the file is not
    /// writable): nothing is closed then, the text is
    /// still here and the saving goes on, so the owner has to keep the note until it is saved.
    @discardableResult
    public func close() -> Bool {
        guard !closed else { return true }
        flushNow()
        if editor.isDirty, editor.conflict != nil {
            // The text of the editor and the file disagree and nobody settled it: the file stays as it is and what
            // was typed goes to a copy beside it.
            guard isPlain, saveLocalCopy() else { return false }
        } else if case .failed = status, editor.isDirty {
            return false
        }
        closed = true
        editor.onEvent = nil
        editor.onTextChange = nil
        return true
    }

    // MARK: Changes on disk

    /// The file was read again after the watcher reported a change.
    public func diskDidChange(_ disk: String) {
        guard !closed else { return }
        debugLog.append("disk \(disk.debugDescription) echoes \(pendingEchoes.map(\.debugDescription)) editor \(editor.text.debugDescription) dirty \(editor.isDirty)")
        if let echo = pendingEchoes.lastIndex(of: disk) {
            pendingEchoes.removeSubrange(0...echo)
            return
        }
        // The disk has the text of the editor, only normalized (the final newline): the same file is reported again
        // (every write and every read of it can come as a change of its own), and loading it would only add the
        // newline to the text the user is typing in.
        if editor.conflict == nil, disk == NoteText.normalized(editor.text) { return }
        pendingEchoes.removeAll()
        editor.externalChange(disk)
        conflict = editor.conflict
    }

    /// The user chose in the conflict dialog.
    public func resolveConflict(_ resolution: ConflictResolution) {
        editor.resolveConflict(resolution)
        conflict = editor.conflict
    }
}

struct WriteFailure: Error, Sendable {
    let message: String
}

/// Runs the writes of a note one after another on a thread of its own (started when there is work, gone when
/// there is none). Dispatch queues and Swift tasks share a pool of threads that is as wide as the machine has
/// cores: when other work keeps all of them, a write that waits for one is late, and a save that was asked for
/// must not wait for that.
final class SerialWriter: @unchecked Sendable {
    private let condition = NSCondition()
    private var jobs: [@Sendable () -> Void] = []
    private var isRunning = false

    /// Queues `job`; it runs after the jobs that were queued before.
    func async(_ job: @escaping @Sendable () -> Void) {
        condition.lock()
        jobs.append(job)
        let start = !isRunning
        isRunning = true
        condition.unlock()
        if start { Thread.detachNewThread { [self] in drain() } }
    }

    /// Runs `body` after the queued jobs and returns what it returned; the caller waits.
    func sync<T>(_ body: @escaping @Sendable () throws -> T) throws -> T {
        let box = ResultBox<T>()
        async { box.finish(Result { try body() }) }
        return try box.wait().get()
    }

    private func drain() {
        while true {
            condition.lock()
            guard !jobs.isEmpty else {
                isRunning = false
                condition.unlock()
                return
            }
            let job = jobs.removeFirst()
            condition.unlock()
            job()
        }
    }

    private final class ResultBox<T>: @unchecked Sendable {
        private let semaphore = DispatchSemaphore(value: 0)
        private var result: Result<T, any Error>?

        func finish(_ value: Result<T, any Error>) {
            result = value
            semaphore.signal()
        }

        func wait() -> Result<T, any Error> {
            semaphore.wait()
            return result ?? .failure(CancellationError())
        }
    }
}
