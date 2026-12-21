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
    /// How the stable ID of the note is prepared: shown from the start, hidden and not as an edit (docs/02, "Stable
    /// note ID"); nil for a file that is no note (a diagram source, a data file).
    @ObservationIgnored let stableID: StableIDPreparation?
    /// The text as the editor has it now, for the preview.
    public private(set) var text: String
    public private(set) var status: SaveStatus = .saved
    /// Set while the file on disk and the editor disagree and the user has to choose.
    public private(set) var conflict: ExternalConflict?

    /// Stores the text of the note and returns what was written (normalized). Plain notes go through `Vault`;
    /// a locked note encrypts first (docs/16), so its text never reaches the disk as plain text.
    public typealias Writer = @Sendable (String) throws -> String
    /// A write that is checked against the disk: it gets the text to store and the text the file is expected to have
    /// now (what the editor last read or wrote), and throws ``VaultError/conflict(_:)`` without writing when the
    /// file is something else.
    public typealias GuardedWriter = @Sendable (_ text: String, _ expected: String) throws -> String
    /// Reads the text of the file as it is now (after a write found it changed).
    public typealias DiskReader = @Sendable () throws -> DiskRead

    /// How a note is written and read back: the pair belongs together (a locked note remembers the file it last saw).
    public struct Access: Sendable {
        let writer: GuardedWriter
        let reader: DiskReader
        let copy: CopyWriter?

        public init(writer: @escaping GuardedWriter, reader: @escaping DiskReader, copy: CopyWriter? = nil) {
            self.writer = writer
            self.reader = reader
            self.copy = copy
        }
    }

    /// Stores the text beside the note under the name `copyPath` and never replaces a file (the kind of the note
    /// decides how: a locked note gets an encrypted copy). Throws ``VaultError/alreadyExists(_:)`` when the name is taken.
    public typealias CopyWriter = @Sendable (_ text: String, _ copyPath: String) throws -> Void

    @ObservationIgnored private var writer: GuardedWriter
    @ObservationIgnored private var diskReader: DiskReader
    /// How a copy of the text is stored when the note is closed with a conflict; `nil` for a note that cannot get one.
    @ObservationIgnored private var copyWriter: CopyWriter?
    /// Gives the writer of an encrypted copy for a plain note whose file was replaced by a locked one (the key is
    /// asked for when it is needed); `nil` or a `nil` result when there is no key to encrypt with.
    @ObservationIgnored private let lockedCopy: (@MainActor () -> CopyWriter?)?
    /// What the file is expected to have for the next write of the queue: the text the newest write stored. A write
    /// that follows another one that has not finished starts from this, not from the baseline of the editor.
    @ObservationIgnored private let expectation = DiskExpectation()
    @ObservationIgnored private let vault: Vault
    /// Whether the text goes to the disk as it is (a locked note is encrypted, so it never gets a plain copy).
    @ObservationIgnored private let isPlain: Bool
    /// Writes of one note never overlap, and a write at closing waits for the ones that started before.
    @ObservationIgnored private let queue = SerialWriter()
    /// What the writes of this editor stored (by hash, a short while): the watcher reports a write more than once, and
    /// a read of the file can arrive late, so a report is not used up by being seen. Cleared when somebody else
    /// changes the file.
    @ObservationIgnored private let saves: OwnWrites
    /// The saves of this editor as long as `vault.ownWrites` keeps them (longer than `saves`): `vault.ownWrites` holds
    /// them too, and this tells them apart from a write of another part of the app. Never emptied by a newer state of
    /// the file or a merge: it also rejects a late read of an earlier save. States that were taken in are added.
    @ObservationIgnored private let editorSaves: OwnWrites
    /// The text (normalized, as bytes) the newest write stored.
    @ObservationIgnored private var newestSave: [UInt8]?
    /// Writes that were started and have not finished; a read made meanwhile can have seen the file before them.
    @ObservationIgnored private var activeWrites = 0
    /// The texts (normalized, as bytes) of the writes that have not finished. A write can take longer than `saves`
    /// remembers (a slow disk, a busy main thread), and its echo is still the app's own write.
    @ObservationIgnored private var pendingSaves: [[UInt8]] = []
    @ObservationIgnored private var lastWriteFinished = Date.distantPast
    @ObservationIgnored private(set) var closed = false
    /// A save was refused because the file is not what the editor knows, and the editor cannot ask the user about it
    /// (what is there cannot be read, or it is the same version that was already offered). Saving is paused until
    /// the file is reported again; `close()` keeps the text in a copy.
    public private(set) var writeBlocked = false
    /// The request that is held back while `writeBlocked`.
    @ObservationIgnored private var blockedRequest: SaveRequest?
    /// The file as the last refused save found it.
    @ObservationIgnored private var lastConflictDisk: String?
    /// Counts the changes of what is known about the file (a write that stored text, a version of the file that was
    /// taken in, a conflict that was settled). A read of the file that was started before such a change describes
    /// something that is gone and is dropped.
    @ObservationIgnored private var stateGeneration = 0
    /// Takes the version that the open conflict shows into what the writer checks against; run when the user chooses.
    @ObservationIgnored private var conflictAdopt: (@Sendable () -> Void)?

    public init(
        vault: Vault, path: String, text: String, autosaveDelay: Duration = .seconds(1),
        maxDelay: Duration = .seconds(10), echoLifetime: TimeInterval = 10, writer: Writer? = nil,
        access: Access? = nil, lockedCopy: (@MainActor () -> CopyWriter?)? = nil,
        versions: SaveVersionRecorder? = nil, assignsStableID: Bool = false
    ) {
        self.lockedCopy = lockedCopy
        saves = OwnWrites(lifetime: echoLifetime)
        editorSaves = OwnWrites(lifetime: vault.ownWrites.lifetime)
        if let access {
            self.writer = access.writer
            diskReader = access.reader
            copyWriter = access.copy
        } else if let writer {
            self.writer = { text, _ in try writer(text) }
            diskReader = { DiskRead(try vault.readNote(at: path)) }
        } else {
            self.writer = { text, expected in  // only a plain note keeps versions, never a locked one
                let written = try vault.writeNote(text, to: path, ifUnchangedFrom: expected)
                versions?.record(path: path, text: written)
                return written
            }
            diskReader = { DiskRead(try vault.readNote(at: path)) }
            copyWriter = { text, copyPath in try vault.createFile(Data(text.utf8), at: copyPath) }
        }
        self.vault = vault
        isPlain = writer == nil && access == nil
        self.path = path
        // The editor works with `\n` only (a file with CRLF is read as the same text); the write restores the form.
        let text = NoteText.withLineFeeds(text)
        let stableID = assignsStableID && Self.takesStableID(path) ? StableIDPreparation(path: path) : nil
        self.stableID = stableID
        editor = EditorSession(
            text: text, autosaveDelay: autosaveDelay, maxDelay: maxDelay, prepare: stableID.map { $0.prepare })
        self.text = editor.text
        editor.onEvent = { [weak self] event in self?.handle(event) }
        editor.onTextChange = { [weak self] in
            guard let self else { return }
            self.text = self.editor.text
            self.stableIDTextDidChange()
        }
    }

    public var isDirty: Bool { editor.isDirty }

    /// The 0-based line the caret is on.
    public var caretLine: EditorLine {
        let end = min(editor.selection.location, (editor.text as NSString).length)
        return EditorLine(editor.text.utf16.prefix(end).reduce(0) { $1 == 10 ? $0 + 1 : $0 })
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
        let predicted = normalizedText(request.text)
        // The file is expected to be what the editor knows, or what the write before this one stores.
        let start = activeWrites > 0 ? nil : editor.baseline
        writeStarted(predicted)
        let (writer, expectation) = (writer, expectation)
        let generation = stateGeneration
        // The write is queued right here, not from a task that starts later: a closing write (`flushNow`) waits
        // for the queue and must find every older write in it, or the older text would land after the newer one.
        queue.async { [weak self] in
            let result: Result<String, WriteFailure>
            do {
                result = .success(try Self.write(request.text, with: writer, expectation, startingFrom: start))
            } catch {
                result = .failure(WriteFailure(error))
            }
            // Back on the main thread without the task pool: it may be busy when the writes are not.
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self?.saved(request, generation: generation, result) }
            }
        }
    }

    /// What is known about the file changed: reads that are on their way are out of date, and the version that a
    /// refused save found is not the last one any more.
    private func stateChanged() {
        stateGeneration += 1
        lastConflictDisk = nil
        conflictAdopt = nil
    }

    private func saved(_ request: SaveRequest, generation: Int, _ result: Result<String, WriteFailure>) {
        switch result {
        case .success(let written):
            // A save that was overtaken (a flush found the file replaced and opened a conflict, or a version of the file
            // was taken in after it started) must not wipe what the newer state holds: the version the conflict offers
            // to adopt when the user chooses.
            if generation == stateGeneration { stateChanged() }
            // Already expected (see `save`); only a writer that stores something else adds an entry.
            if written != normalizedText(request.text) { expectEcho(of: written) }
            writeFinished(normalizedText(request.text), stored: true)
            editor.didSave(request)
            status = editor.isDirty ? .unsaved : .saved
        case .failure(let failure) where failure.isConflict:
            // The file is not what the editor knew: somebody else changed it and the watcher has not said so yet.
            // Nothing was written. The request stays out until the file is read, so no other save slips in.
            writeFinished(normalizedText(request.text), stored: false)
            if generation == stateGeneration {
                status = .unsaved
                readDiskAfterConflict(of: request)
            } else {
                // A write stored text (or the file was taken in) after this one started: what it found is old.
                editor.saveFailed(request)
                status = editor.isDirty ? .unsaved : .saved
            }
        case .failure(let failure):
            // Nothing was stored; an echo that is reported anyway is a read of the file as it was.
            writeFinished(normalizedText(request.text), stored: false)
            editor.saveFailed(request)
            status = .failed(failure.message)
        }
    }

    /// Runs one write: `start` (when given) is what the file is expected to have; a successful write is what the next
    /// write of the queue expects.
    private nonisolated static func write(
        _ text: String, with writer: GuardedWriter, _ expectation: DiskExpectation, startingFrom start: String?
    ) throws -> String {
        if let start { expectation.set(start) }
        let written = try writer(text, expectation.get())
        expectation.set(written)
        return written
    }

    /// A write found the file changed by somebody else. The file is read (off the main thread) and handled like a
    /// change the watcher reported: the user chooses (docs/03). The watcher's own filter for echoes of the app's writes
    /// is not used: a write was refused, so what is on the disk is not a write of this editor.
    private func readDiskAfterConflict(of request: SaveRequest) {
        let reader = diskReader
        let generation = stateGeneration
        Task { [weak self] in
            let result = await OffMain.job { () -> Result<DiskRead, WriteFailure> in
                do { return .success(try reader()) } catch { return .failure(WriteFailure(error)) }
            }.value
            self?.diskRead(after: request, generation: generation, result)
        }
    }

    private func diskRead(after request: SaveRequest, generation: Int, _ result: Result<DiskRead, WriteFailure>) {
        guard !closed else { return }
        guard generation == stateGeneration else {
            // A write stored text or a newer version of the file was taken in while the file was being read: what
            // was read is old. The save is tried again if text is still unsaved.
            editor.saveFailed(request)
            status = editor.isDirty ? .unsaved : .saved
            return
        }
        switch result {
        case .success(let read):
            let disk = read.text
            if editor.conflict == nil, disk == lastConflictDisk {
                // The same version again: asking again, or trying again, would only repeat itself.
                block(request)
                return
            }
            if editor.conflict == nil { take(read) }
            lastConflictDisk = disk
            editor.saveFailed(request)
            status = editor.isDirty ? .unsaved : .saved
        case .failure:
            block(request)
        }
    }

    /// The editor takes in a version of the file that a read found (main actor, the read is current): the editor
    /// settles it, and what the writer checks against moves to it now, or when the user chooses if there is a question.
    private func take(_ read: DiskRead) {
        settleChangedDisk(read.text)
        if editor.conflict == nil { read.adopt?() } else { conflictAdopt = read.adopt }
    }

    /// Holds the save back: the request stays out, so nothing writes (and nothing retries) until the file is reported
    /// again. The text stays in the editor and goes to a copy when the note is closed.
    private func block(_ request: SaveRequest) {
        writeBlocked = true
        blockedRequest = request
        status = .failed(
            String(
                localized:
                    "The note was replaced by something else, so it is not saved over. Your text is kept and saved beside it on closing."
            ))
    }

    private func releaseBlock() {
        guard writeBlocked else { return }
        writeBlocked = false
        lastConflictDisk = nil
        if let request = blockedRequest {
            blockedRequest = nil
            editor.saveFailed(request)
        }
    }

    /// Writes the text of the editor to `Name (local copy).md` (a number is added when it exists); a diagram file keeps
    /// its extension (`flow (local copy).puml`), so the copy is a diagram too. A locked note
    /// (or a diagram file that was encrypted) gets `Name (local copy).md.n62lock`, encrypted, never a readable copy.
    /// A plain note whose file was locked elsewhere meanwhile (a `.n62lock` twin exists) or that is being locked
    /// right now gets an encrypted copy too; without a key to encrypt with nothing is written and the text stays
    /// in the editor.
    private func saveLocalCopy() -> Bool {
        var suffix = Self.lockedSuffix(of: path)
        var writer = copyWriter
        if suffix.isEmpty, hasLockedTwin {
            guard let encrypting = lockedCopy?() else { return false }
            (writer, suffix) = (encrypting, Vault.lockedSuffix)
        }
        guard let writer else { return false }
        let original = String(path.dropLast(Self.lockedSuffix(of: path).count))
        let stem = (original as NSString).deletingPathExtension
        let fileExtension = !isPlainText ? "md" : (original as NSString).pathExtension
        let text = normalizedText(editor.text)
        for number in 1..<100 {
            let copy = stem + (number == 1 ? " (local copy)" : " (local copy \(number))") + "." + fileExtension + suffix
            do {
                try writer(text, copy)
                return true
            } catch VaultError.alreadyExists {
                continue
            } catch {
                return false
            }
        }
        return false
    }

    /// The plain note has a locked file beside it now (another device or session locked it), or is being locked:
    /// its text must never be written as a readable file again.
    private var hasLockedTwin: Bool {
        // A diagram file has one too when its note was protected and the file was encrypted as its attachment.
        // A note being locked now gets its twin in a moment: its text must not be left in a readable copy either.
        if vault.lockGate.isLocking(path) { return true }
        guard let twin = try? vault.url(for: path + Vault.lockedSuffix) else { return false }
        var info = stat()
        return lstat(twin.path, &info) == 0
    }

    /// The text as the vault stores it for this file: a data file (#832) keeps the lines at its end.
    private func normalizedText(_ text: String) -> String { NoteText.normalized(text, at: path) }

    private func expectEcho(of written: String) {
        saves.record(written, at: path)
        editorSaves.record(written, at: path)
        newestSave = Array(normalizedText(written).utf8)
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
        if stored {
            saves.record(predicted, at: path)
            editorSaves.record(predicted, at: path)
        }
        lastWriteFinished = Date()
    }

    /// ⌘S: writes the unsaved changes now (without waiting for the debounce).
    public func saveNow() {
        editor.flush()
    }

    /// Writes unsaved changes on the calling thread (closing a note, quitting the app): nothing may be lost
    /// when the process ends right after. A conflict that is not settled keeps the file as it is. When the file was
    /// changed by another part of the app and the change was merged into the text, the write is tried again with
    /// the merged text (a few times); what is still unsaved after that is left dirty, never reported as saved.
    public func flushNow() {
        for _ in 0..<3 {
            guard editor.isDirty, editor.conflict == nil else { return }
            guard flushOnce() else { return }
        }
    }

    /// One synchronous write. Returns `true` when the file was changed by somebody else and the editor took that in
    /// without a question (merged), so that the text is to be written again.
    private func flushOnce() -> Bool {
        editor.repairForSave()
        let text = editor.text
        let start = activeWrites > 0 ? nil : editor.baseline
        let (writer, expectation, reader) = (writer, expectation, diskReader)
        do {
            let written = try queue.sync { try Self.write(text, with: writer, expectation, startingFrom: start) }
            stateChanged()
            expectEcho(of: written)
            lastWriteFinished = Date()
            status = .saved
            editor.didWriteDirectly(text)
            releaseBlock()
        } catch VaultError.conflict {
            // Somebody else changed the file and nothing was written. The text must not be dropped: the editor
            // gets a conflict, and `close()` keeps what was typed in a copy beside the file.
            do {
                let read = try reader()
                let disk = read.text
                if editor.conflict == nil, disk == lastConflictDisk {
                    writeBlocked = true
                } else {
                    take(read)
                }
                lastConflictDisk = disk
                status = .unsaved
                return editor.conflict == nil && editor.isDirty && !writeBlocked
            } catch {
                writeBlocked = true
                status = .failed(NoteFailure(error).message)
            }
        } catch {
            status = .failed(NoteFailure(error).message)
        }
        return false
    }

    /// Writes the unsaved changes; `true` when text is left that `close(finally:)` could not keep (a plain note locked
    /// elsewhere in a vault without a key may get no readable copy). The app asks before it quits then.
    public func textWouldBeLostOnQuit() -> Bool {
        guard !closed else { return false }
        flushNow()
        guard editor.isDirty else { return false }
        // A plain note locked elsewhere keeps its text only in an encrypted copy, which needs the key of the vault.
        let lockedHere = Self.lockedSuffix(of: path).isEmpty && hasLockedTwin
        return !(lockedHere ? lockedCopy?() != nil : copyWriter != nil)
    }

    /// The note is closed: unsaved changes are written (with an unsettled conflict they go to a local copy), the
    /// session lets go of the callbacks. Returns `false` when the write failed (the disk is full, the file is not
    /// writable): nothing is closed then, the text is
    /// still here and the saving goes on, so the owner has to keep the note until it is saved.
    ///
    /// With `finally` (the session ends, nothing will retry) text that could not be written for any other reason
    /// goes to a copy beside the note too.
    @discardableResult
    public func close(finally: Bool = false) -> Bool {
        guard !closed else { return true }
        flushNow()
        if editor.isDirty, editor.conflict != nil || writeBlocked {
            // The text of the editor and the file disagree and nobody settled it: the file stays as it is and what
            // was typed goes to a copy beside it.
            guard saveLocalCopy() else { return false }
        } else if editor.isDirty {
            // Not written (a failed write, a merge that was not written yet): the note stays open and keeps trying,
            // unless this is the end.
            guard finally, saveLocalCopy() else { return false }
        }
        closed = true
        editor.onEvent = nil
        editor.onTextChange = nil
        return true
    }

    // MARK: Changes on disk

    /// The file was read again after the watcher reported a change. `readStartedAt` is when that read began: a read
    /// that began before the last own write finished can show the file as an older write left it.
    ///
    /// - Returns: `true` when the file is a state of its own that the editor took in or asked about (not the echo
    ///   of a write of this editor, and not a read that may predate one).
    @discardableResult
    public func diskDidChange(_ disk: String, readStartedAt: Date = Date()) -> Bool {
        guard !closed else { return false }
        let disk = NoteText.withLineFeeds(disk)
        let bytes = Array(normalizedText(disk).utf8)
        let mayBeOlder = activeWrites > 0 || readStartedAt < lastWriteFinished
        let isOwnSave = pendingSaves.contains(bytes) || saves.contains(disk, at: path)
        // A read that began before the newest write finished can show any earlier save of this editor, also one that a
        // merge already took out of the echo filter (`editorSaves` outlives it); a fresh read of it is a restore.
        let isEarlierSave = mayBeOlder && editorSaves.contains(disk, at: path)
        if isOwnSave && (bytes == newestSave || mayBeOlder) || isEarlierSave {
            // The echo of a write of this editor (the newest one, or an older one that was read late): nothing
            // changed. The disk has the text of the editor only normalized (the final newline): that is the
            // baseline, and loading it would only add the newline to the text the user is typing in.
            if editor.conflict == nil, disk != editor.text, disk == normalizedText(editor.text) {
                editor.acknowledgeDisk(disk)
            }
            return false
        }
        settleChangedDisk(disk)
        releaseBlock()
        return !mayBeOlder
    }

    /// The writes that are finished no longer explain a state of the file (`pendingSaves` is kept: those writes are
    /// still on their way).
    ///
    /// `editorSaves` stays: it lets a read that began before the newer state reject an earlier save (see
    /// `diskDidChange`), and it keeps a restored earlier save from being merged as an edit of another part of the app.
    private func forgetFinishedWrites() {
        saves.forget(path)
        vault.ownWrites.forget(path)
        newestSave = nil
    }

    /// The file has content that is not a write of this editor: the editor takes it, merges it or asks the user.
    private func settleChangedDisk(_ disk: String) {
        stateChanged()
        if editor.conflict == nil, disk != editor.text, disk == normalizedText(editor.text) {
            // A newer state of the file is taken in: the finished writes before it are over, their text restored later
            // is a change of somebody else (writes that are still running keep their prediction).
            forgetFinishedWrites()
            editorSaves.record(disk, at: path)
            editor.acknowledgeDisk(disk)
            return
        }
        if absorbOwnChange(disk) {
            saves.forget(path)
            newestSave = nil
            // The state that the editor took in is not a write of another part of the app any more: a report of it
            // again (or a later restore of it by somebody else) must not be merged back behind the user's back.
            editorSaves.record(disk, at: path)
            return
        }
        // Content the app wrote before this change must not count as its own write again (a restored version).
        forgetFinishedWrites()
        // A disk that is what the editor started from needs no question; the next save is checked against it.
        if editor.externalChange(disk) == .unchanged { editor.acknowledgeDisk(disk) }
        conflict = editor.conflict
    }

    /// Another way to write and read the same note: a locked note decrypted again remembers the file it read. It is
    /// used only when that read is a state of its own, not the echo of a write of this editor (which has set it).
    func use(_ access: Access) {
        writer = access.writer
        diskReader = access.reader
    }

    /// Another part of the app (a view, a link refactor, a task notification) changed the note while it is open and
    /// the user has typed: that change is merged into the text of the editor, no question is asked. `false` when it
    /// was not the app's own write, nothing is unsaved (the editor takes the file as it is) or the two changes
    /// overlap (the user decides).
    private func absorbOwnChange(_ disk: String) -> Bool {
        guard isPlain, editor.conflict == nil, editor.isDirty, vault.ownWrites.contains(disk, at: path) else {
            return false
        }
        // `vault.ownWrites` holds the saves of this editor too. An older one that somebody restored is a change of
        // somebody else, not an edit of another part of the app.
        guard !editorSaves.contains(disk, at: path), !pendingSaves.contains(Array(normalizedText(disk).utf8))
        else { return false }
        let local = editor.text
        let base = normalizedText(editor.baseline)
        let ours = normalizedText(local)
        let merge = Diff3.merge(
            base: Data(base.utf8), local: Data(ours.utf8), remote: Data(normalizedText(disk).utf8))
        guard case .merged(let data) = merge, var merged = String(data: data, encoding: .utf8) else { return false }
        // The trailing newlines are the editor's own (none, or blank lines the user is typing on), not the file's.
        while merged.hasSuffix("\n") { merged.removeLast() }
        merged += String(local.reversed().prefix { $0 == "\n" })
        return editor.absorbOwnChange(disk: disk, merged: merged)
    }

    /// The user chose in the conflict dialog.
    public func resolveConflict(_ resolution: ConflictResolution) {
        let adopt = conflictAdopt
        stateChanged()
        // The user has seen the version of the file and chose what to do with it: the next write is checked against it.
        adopt?()
        editor.resolveConflict(resolution)
        conflict = editor.conflict
    }
}
