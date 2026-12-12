import EditorKit
import Foundation
import Observation
import VaultKit

import enum SyncKit.Diff3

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
    /// What the writes of this editor stored (by hash, a short while): the watcher reports a write more than once, and
    /// a read of the file can arrive late, so a report is not used up by being seen. Cleared when somebody else
    /// changes the file.
    @ObservationIgnored private let saves: OwnWrites
    /// The text (normalized, as bytes) the newest write stored.
    @ObservationIgnored private var newestSave: [UInt8]?
    /// Writes that were started and have not finished; a read made meanwhile can have seen the file before them.
    @ObservationIgnored private var activeWrites = 0
    /// The texts (normalized, as bytes) of the writes that have not finished. A write can take longer than `saves`
    /// remembers (a slow disk, a busy main thread), and its echo is still the app's own write.
    @ObservationIgnored private var pendingSaves: [[UInt8]] = []
    @ObservationIgnored private var lastWriteFinished = Date.distantPast
    @ObservationIgnored private var closed = false

    public init(
        vault: Vault, path: String, text: String, autosaveDelay: Duration = .seconds(1),
        maxDelay: Duration = .seconds(10), echoLifetime: TimeInterval = 10, writer: Writer? = nil
    ) {
        saves = OwnWrites(lifetime: echoLifetime)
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

    /// The text that is selected in the editor, `nil` when nothing is.
    public var selectedText: String? {
        let selection = editor.selection
        let ns = editor.text as NSString
        guard selection.length > 0, selection.location >= 0, NSMaxRange(selection) <= ns.length else { return nil }
        return ns.substring(with: selection)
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
        writeStarted(predicted)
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
        switch result {
        case .success(let written):
            // Already expected (see `save`); only a writer that stores something else adds an entry.
            if written != NoteText.normalized(request.text) { expectEcho(of: written) }
            writeFinished(NoteText.normalized(request.text), stored: true)
            editor.didSave(request)
            status = editor.isDirty ? .unsaved : .saved
        case .failure(let failure):
            // Nothing was stored; an echo that is reported anyway is a read of the file as it was.
            writeFinished(NoteText.normalized(request.text), stored: false)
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
        saves.record(written, at: path)
        newestSave = Array(NoteText.normalized(written).utf8)
    }

    private func writeStarted(_ predicted: String) {
        activeWrites += 1
        pendingSaves.append(Array(predicted.utf8))
        expectEcho(of: predicted)
    }

    private func writeFinished(_ predicted: String, stored: Bool) {
        activeWrites = max(0, activeWrites - 1)
        if let index = pendingSaves.firstIndex(of: Array(predicted.utf8)) { pendingSaves.remove(at: index) }
        // The echo can come any time from now on: the write is remembered from its end, not from its start.
        if stored { saves.record(predicted, at: path) }
        lastWriteFinished = Date()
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
            lastWriteFinished = Date()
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

    /// The file was read again after the watcher reported a change. `readStartedAt` is when that read began: a read
    /// that began before the last own write finished can show the file as an older write left it.
    public func diskDidChange(_ disk: String, readStartedAt: Date = Date()) {
        guard !closed else { return }
        let bytes = Array(NoteText.normalized(disk).utf8)
        let mayBeOlder = activeWrites > 0 || readStartedAt < lastWriteFinished
        let isOwnSave = pendingSaves.contains(bytes) || saves.contains(disk, at: path)
        if isOwnSave, bytes == newestSave || mayBeOlder {
            // The echo of a write of this editor (the newest one, or an older one that was read late): nothing
            // changed. The disk has the text of the editor only normalized (the final newline): that is the
            // baseline, and loading it would only add the newline to the text the user is typing in.
            if editor.conflict == nil, disk != editor.text, disk == NoteText.normalized(editor.text) {
                editor.acknowledgeDisk(disk)
            }
            return
        }
        if editor.conflict == nil, disk != editor.text, disk == NoteText.normalized(editor.text) {
            editor.acknowledgeDisk(disk)
            return
        }
        if absorbOwnChange(disk) { return }
        // Content the app wrote before this change must not count as its own write again (a restored version).
        saves.forget(path)
        vault.ownWrites.forget(path)
        newestSave = nil
        editor.externalChange(disk)
        conflict = editor.conflict
    }

    /// Another part of the app (a view, a link refactor, a task notification) changed the note while it is open and
    /// the user has typed: that change is merged into the text of the editor, no question is asked. `false` when it
    /// was not the app's own write, nothing is unsaved (the editor takes the file as it is) or the two changes
    /// overlap (the user decides).
    private func absorbOwnChange(_ disk: String) -> Bool {
        guard isPlain, editor.conflict == nil, editor.isDirty, vault.ownWrites.contains(disk, at: path) else {
            return false
        }
        let local = editor.text
        guard !local.contains("\r"), !editor.baseline.contains("\r") else { return false }
        let base = NoteText.normalized(editor.baseline)
        let ours = NoteText.normalized(local)
        let merge = Diff3.merge(base: Data(base.utf8), local: Data(ours.utf8), remote: Data(disk.utf8))
        guard case .merged(let data) = merge, var merged = String(data: data, encoding: .utf8) else { return false }
        // The trailing newlines are the editor's own (none, or blank lines the user is typing on), not the file's.
        while merged.hasSuffix("\n") { merged.removeLast() }
        merged += String(local.reversed().prefix { $0 == "\n" })
        return editor.absorbOwnChange(disk: disk, merged: merged)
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
