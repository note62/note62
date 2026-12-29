import AgentKit
import EditorKit
import Foundation
import IndexKit
import MarkdownKit
import OSLog
import TasksKit
import VaultKit
import ViewsKit

/// Writes into the notes what was checked in a widget (docs/10, ADR 0013), with the code of the views. A record is
/// deleted only after the note was written or the check was refused; a record that cannot be read is put aside.
@MainActor
public final class TaskCheckIntake {
    /// Why a check was not written. Nothing of the note is named: it may be locked.
    public enum Refusal: Equatable, Sendable {
        /// The note is protected with a password now.
        case locked
        /// The task changed, moved out of reach or is there more than once.
        case changed
        /// The same two for a habit: its note is locked, or is no habit that can be found.
        case habitLocked
        case habitChanged
    }

    /// What one run did.
    public struct Result: Equatable, Sendable {
        public var written = 0
        public var refused: [Refusal] = []
        /// Records left for a later run (another vault, a failed write, a note that could not be saved).
        public var kept = 0
        /// A record waits for a note that is not downloaded; iCloud was asked for it, so another run may write it soon.
        public var awaitsDownload = false
    }

    private enum Outcome {
        case written
        /// The task is done already: nothing to write.
        case done
        case refused(Refusal)
        case kept
        /// The note is not on this device now.
        case notDownloaded
    }

    private static let log = Logger(subsystem: "app.note62", category: "task-checks")

    private let mailbox: TaskCheckMailbox
    private var last: Task<Result, Never>?
    private let wrote: @MainActor (VaultSession) async -> Void

    /// - Parameter wrote: what has to follow a run that wrote into a note (the sending of the change). It is part of
    ///   the run: a run asked for meanwhile, which finds nothing left, returns only after it.
    public init(mailbox: TaskCheckMailbox, wrote: @escaping @MainActor (VaultSession) async -> Void = { _ in }) {
        self.mailbox = mailbox
        self.wrote = wrote
    }

    /// Handles the records of the vault of `session`, oldest first. A session still reading its vault leaves them.
    /// Runs asked for during another one wait for it: two windows may show two vaults.
    public func drain(into session: VaultSession) async -> Result {
        let previous = last
        let task = Task {
            _ = await previous?.value
            let result = await run(session)
            if result.written > 0 { await wrote(session) }
            return result
        }
        last = task
        return await task.value
    }

    private func run(_ session: VaultSession) async -> Result {
        var result = Result()
        var seen: Set<String> = []
        // Records that come while the run goes on are taken by it too.
        while let entry = mailbox.pending().first(where: { seen.insert($0.id).inserted }) {
            let check: TaskCheck
            do {
                check = try mailbox.read(entry)
            } catch is DecodingError {
                try? mailbox.reject(entry, reason: "Not a valid record.")
                continue
            } catch {
                result.kept += 1
                continue
            }
            await session.waitForIndex()
            guard check.vaultID == session.vault.id, !session.isStopped, !session.isLoading else {
                result.kept += 1
                continue
            }
            let outcome = await apply(check, to: session)
            switch outcome {
            case .written:
                result.written += 1
            case .done:
                break
            case .refused(let reason):
                result.refused.append(reason)
            case .kept, .notDownloaded:
                if case .notDownloaded = outcome { result.awaitsDownload = true }
                result.kept += 1
                continue
            }
            do {
                try mailbox.remove(entry)
            } catch {
                // It is found done the next time.
                Self.log.error("A task check was not deleted: \(error.localizedDescription)")
            }
        }
        return result
    }

    private func apply(_ check: TaskCheck, to session: VaultSession) async -> Outcome {
        let path: String
        switch await locate(check, in: session) {
        case .at(let found): path = found
        case .stop(let outcome): return outcome
        }
        if let day = check.day { return checkHabit(day, of: check, at: path, in: session) }
        // Another try when the file changed between the reading and the writing (the sync, another program).
        for attempt in 1...3 {
            guard !session.vault.lockGate.isLocking(path) else { return .refused(.locked) }
            guard let text = session.currentText(ofNote: path) else { return .kept }
            guard Self.isNote(of: check, text: text) else { return .refused(.changed) }
            guard let task = Self.find(check, in: TaskItem.parseAll(in: text)) else { return .refused(.changed) }
            switch task.state {
            case .done: return isSaved(path, in: session) ? .done : .kept
            case .cancelled, .postponed: return .refused(.changed)
            case .open, .inProgress: break
            }
            let line: NoteLine =
                session.editor(holding: path) == nil
                ? .disk(DiskLine(task.lineNumber)) : .editor(EditorLine(task.lineNumber))
            do {
                try session.toggleTask(inNote: path, line: line, source: task.source, now: check.tapped)
                return isSaved(path, in: session) ? .written : .kept
            } catch ViewEditError.noteBeingLocked {
                return .refused(.locked)
            } catch {
                Self.log.error("A task check was not written (try \(attempt)): \(error.localizedDescription)")
            }
        }
        return .kept
    }

    private enum Location {
        case at(String)
        /// There is nothing to write into, now or at all.
        case stop(Outcome)
    }

    /// Where the note of the record is now.
    private func locate(_ check: TaskCheck, in session: VaultSession) async -> Location {
        let access = AgentNoteAccess(vault: session.vault, closesJournals: false)
        guard isHere(check.path, in: session) else { return .stop(.notDownloaded) }
        // A file that cannot be read now says nothing about the check: the record waits.
        guard !isUnreadable(check.path, in: session) else { return .stop(.kept) }
        if access.canUseNow(check.path), isNote(of: check, at: check.path, in: session) { return .at(check.path) }
        // Renamed or moved, maybe with another note at its old path now: the stable ID still finds it.
        let found =
            if let id = check.note { try? await session.index?.note(stableID: id) } else { IndexedNote?.none }
        if let found, !isHere(found.path, in: session) { return .stop(.notDownloaded) }
        if let found, isUnreadable(found.path, in: session) { return .stop(.kept) }
        guard let found, access.canUseNow(found.path) else {
            let isHabit = check.day != nil
            return .stop(
                .refused(
                    isLocked(check.path, in: session)
                        ? (isHabit ? .habitLocked : .locked) : (isHabit ? .habitChanged : .changed)))
        }
        return .at(found.path)
    }

    /// Writes the day into the record of the habit. A day that is checked already needs nothing.
    private func checkHabit(_ name: String, of check: TaskCheck, at path: String, in session: VaultSession) -> Outcome {
        guard let day = TaskDate(name) else { return .refused(.habitChanged) }
        // Another try when the file changed between the reading and the writing.
        for _ in 1...3 {
            guard !session.vault.lockGate.isLocking(path) else { return .refused(.habitLocked) }
            guard let text = session.currentText(ofNote: path) else { return .kept }
            guard Self.isNote(of: check, text: text), HabitGoal.of(note: text) != nil else {
                return .refused(.habitChanged)
            }
            if HabitRecord(note: text).days.contains(day) { return isSaved(path, in: session) ? .done : .kept }
            if session.setHabit(atPath: path, checked: true, on: day) {
                return isSaved(path, in: session) ? .written : .kept
            }
            // The record waits; a window says nothing about a write the person did not make here.
            session.dismissHabitFailure()
        }
        return .kept
    }

    /// Whether the file at `path` is the note of the record; a note without a stable ID is known by its path only.
    private func isNote(of check: TaskCheck, at path: String, in session: VaultSession) -> Bool {
        guard check.note != nil else { return true }
        guard let text = session.currentText(ofNote: path) else { return false }
        return Self.isNote(of: check, text: text)
    }

    private static func isNote(of check: TaskCheck, text: String) -> Bool {
        guard let id = check.note else { return true }
        return MarkdownDocument(text).frontmatter?.noteID == id
    }

    /// Whether the note is on this device (or is not there at all). iCloud is asked for one that is not.
    private func isHere(_ path: String, in session: VaultSession) -> Bool {
        guard !session.vault.isDownloaded(path) else { return true }
        session.vault.requestDownload(path)
        return false
    }

    /// Whether there is a file at `path` whose content cannot be had at the moment.
    private func isUnreadable(_ path: String, in session: VaultSession) -> Bool {
        guard let url = try? session.vault.url(for: path) else { return false }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path(percentEncoded: false), isDirectory: &isDirectory),
            !isDirectory.boolValue
        else { return false }
        do {
            let handle = try FileHandle(forReadingFrom: url)
            defer { try? handle.close() }
            _ = try handle.read(upToCount: 1)
            return false
        } catch {
            return true
        }
    }

    private func isLocked(_ path: String, in session: VaultSession) -> Bool {
        if session.isLockedPath(path) || session.vault.lockGate.isLocking(path) { return true }
        guard let url = try? session.vault.url(for: path) else { return false }
        // The plain file is there but not usable: the locked form was written over it. Or its locked twin is there.
        return FileManager.default.fileExists(atPath: url.path(percentEncoded: false))
            || FileManager.default.fileExists(atPath: url.path(percentEncoded: false) + Vault.lockedSuffix)
    }

    /// An open note is written when its editor saved; until then the record stays.
    private func isSaved(_ path: String, in session: VaultSession) -> Bool {
        guard let open = session.editor(holding: path) else { return true }
        open.flushNow()
        return !open.isDirty
    }

    /// The task of the record in the note as it is now: by its block ID, else the same line at the same place, else
    /// the only same line. A done task that reads the same means the check may be in already (the same tap twice, a
    /// record that stayed): then no other line stands in for it. Without any open same line it is in. `nil`: gone,
    /// more than one, or in doubt.
    static func find(_ check: TaskCheck, in tasks: [TaskItem]) -> TaskItem? {
        guard let wanted = TaskItem.parse(line: check.source) else { return nil }
        if let block = wanted.blockID {
            let marked = tasks.filter { $0.blockID == block }
            if marked.count == 1 { return marked[0] }
        }
        if let task = tasks.first(where: { $0.lineNumber == check.line }), task.source == check.source { return task }
        let done = tasks.filter {
            $0.state == .done && $0.text == wanted.text && $0.due == wanted.due && $0.tags == wanted.tags
                && $0.priority == wanted.priority
        }
        // Done where the record saw it. A repeating task adds a line, so there the place says nothing.
        if wanted.recurrence == nil, let task = done.first(where: { $0.lineNumber == check.line }) { return task }
        let same = tasks.filter { $0.source == check.source }
        if same.isEmpty { return done.first }
        return same.count == 1 && done.isEmpty ? same[0] : nil
    }
}
