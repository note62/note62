import Foundation
import IndexKit
import OSLog
import VaultKit

/// Writes what shortcuts left while the device was locked (``IntentRecord``), with the functions of the intents, so by
/// their rules for protected folders. A record is deleted only after it was written; one that cannot be written now
/// stays, one that cannot be read at all is put aside.
@MainActor
public final class IntentRecordIntake {
    /// What one run did.
    public struct Result: Equatable, Sendable {
        public var written = 0
        /// Records left for a later run.
        public var kept = 0
    }

    private static let log = Logger(subsystem: "app.note62", category: "intent-records")

    private let mailbox: IntentRecordMailbox
    /// Deletes a handled record (a seam for tests; the mailbox does it).
    private let remove: (IntentRecordMailbox.Entry) throws -> Void
    private var last: Task<Result, Never>?

    public init(mailbox: IntentRecordMailbox, remove: ((IntentRecordMailbox.Entry) throws -> Void)? = nil) {
        self.mailbox = mailbox
        self.remove = remove ?? { try mailbox.remove($0) }
    }

    /// The vaults something waits for.
    public var waitingVaults: Set<UUID> {
        Set(mailbox.pending().compactMap { try? mailbox.read($0).vaultID })
    }

    /// Handles the records of the vault of `session`, oldest first. Runs asked for during another one wait for it.
    public func drain(into session: VaultSession) async -> Result {
        let previous = last
        let task = Task {
            _ = await previous?.value
            return await run(session)
        }
        last = task
        return await task.value
    }

    private func run(_ session: VaultSession) async -> Result {
        var result = Result()
        for entry in mailbox.pending() {
            let record: IntentRecord
            do {
                record = try mailbox.read(entry)
            } catch is DecodingError {
                try? mailbox.reject(entry, reason: "Not a valid record.")
                continue
            } catch {
                result.kept += 1
                continue
            }
            await session.waitForIndex()
            guard record.vaultID == session.vault.id, !session.isStopped, !session.isLoading else {
                result.kept += 1
                continue
            }
            do {
                switch record.kind {
                case .inbox: try await writeNote(record, entry, session)
                case .task: try await writeTask(record.text, entry, session)
                }
                result.written += 1
            } catch {
                // The text of the record is not logged.
                Self.log.error("A record of a shortcut was not written: \(String(describing: error))")
                result.kept += 1
                continue
            }
            do { try remove(entry) } catch {
                // It is found written the next time.
                Self.log.error("A record of a shortcut was not deleted: \(error.localizedDescription)")
            }
        }
        return result
    }

    /// The note gets the identity of the record as its stable ID: a run after one that ended before the mark finds it.
    /// The ID of an encrypted note cannot be read, so the record also remembers the file before it is written.
    private func writeNote(
        _ record: IntentRecord, _ entry: IntentRecordMailbox.Entry, _ session: VaultSession
    ) async throws {
        guard mailbox.doneNote(for: entry) == nil else { return }
        let id = UUID(uuidString: entry.id) ?? UUID()
        if try await session.index?.note(stableID: id.uuidString.lowercased()) != nil { return }
        let vault = session.vault
        if let planned = record.planned {
            let isWritten = try await OffMain.job { try Self.isWritten(planned, in: vault) }.value
            if isWritten { return }
        }
        let mailbox = mailbox
        let path = try await session.intentAddToInbox(record.text, id: id) { path, data in
            var planning = record
            planning.planned = .init(path: path, digest: StoringMark.digest(of: data))
            try mailbox.replace(entry, with: planning)
        }
        try? mailbox.markDone(entry, note: path)
    }

    /// Whether an earlier run wrote the planned file. Another file with its name says no: the note is written under
    /// the next one.
    /// - Throws: when the file is there and cannot be read now: that is not "no".
    private nonisolated static func isWritten(_ planned: IntentRecord.PlannedFile, in vault: Vault) throws -> Bool {
        guard vault.isDownloaded(planned.path) else {
            vault.requestDownload(planned.path)
            throw NoteIntentFailure.failed
        }
        var isFolder: ObjCBool = false
        guard let url = try? vault.url(for: planned.path),
            FileManager.default.fileExists(atPath: url.path, isDirectory: &isFolder), !isFolder.boolValue
        else { return false }
        return StoringMark.digest(of: try Data(contentsOf: url)) == planned.digest
    }

    /// A line has no identity, so the mark is made before the write and says how many such lines there were: more of
    /// them now mean that an earlier run wrote it.
    private func writeTask(_ line: String, _ entry: IntentRecordMailbox.Entry, _ session: VaultSession) async throws {
        let count = try session.intentTaskCount(of: line)
        if let before = mailbox.doneNote(for: entry).flatMap(Int.init), count > before { return }
        try mailbox.markDone(entry, note: String(count))
        do {
            try await session.intentAddTask(line: line)
        } catch {
            // Nothing was written. The mark must not stay: the same line of another record would pass for this one.
            try? mailbox.clearDone(entry)
            throw error
        }
    }
}
