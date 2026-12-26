import AgentKit
import EditorKit
import Foundation
import IndexKit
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
    }

    /// What one run did.
    public struct Result: Equatable, Sendable {
        public var written = 0
        public var refused: [Refusal] = []
        /// Records left for a later run (another vault, a failed write, a note that could not be saved).
        public var kept = 0
    }

    private enum Outcome {
        case written
        /// The task is done already: nothing to write.
        case done
        case refused(Refusal)
        case kept
    }

    private static let log = Logger(subsystem: "app.note62", category: "task-checks")

    private let mailbox: TaskCheckMailbox
    private var running = false

    public init(mailbox: TaskCheckMailbox) {
        self.mailbox = mailbox
    }

    /// Handles the records of the vault of `session`, oldest first. A session still reading its vault leaves them.
    public func drain(into session: VaultSession) async -> Result {
        var result = Result()
        guard !running else { return result }
        running = true
        defer { running = false }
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
            switch await apply(check, to: session) {
            case .written:
                result.written += 1
            case .done:
                break
            case .refused(let reason):
                result.refused.append(reason)
            case .kept:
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
        let access = AgentNoteAccess(vault: session.vault, excludedFolders: [])
        var path = check.path
        if !access.canUseNow(path) {
            if isLocked(path, in: session) { return .refused(.locked) }
            // Renamed or moved: the stable ID still finds it.
            guard let id = check.note, let found = try? await session.index?.note(stableID: id),
                access.canUseNow(found.path)
            else { return .refused(.changed) }
            path = found.path
        }
        // Another try when the file changed between the reading and the writing (the sync, another program).
        for attempt in 1...3 {
            guard !session.vault.lockGate.isLocking(path) else { return .refused(.locked) }
            guard let text = session.currentText(ofNote: path) else { return .kept }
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
    /// the only same line. A done task with the same text and date means the check is in already (the same tap twice,
    /// a repeating task whose next occurrence took the place). `nil`: gone or more than one.
    static func find(_ check: TaskCheck, in tasks: [TaskItem]) -> TaskItem? {
        guard let wanted = TaskItem.parse(line: check.source) else { return nil }
        if let block = wanted.blockID {
            let marked = tasks.filter { $0.blockID == block }
            if marked.count == 1 { return marked[0] }
        }
        if let task = tasks.first(where: { $0.lineNumber == check.line }), task.source == check.source { return task }
        if let done = tasks.first(where: { $0.state == .done && $0.text == wanted.text && $0.due == wanted.due }) {
            return done
        }
        let same = tasks.filter { $0.source == check.source }
        return same.count == 1 ? same[0] : nil
    }
}
