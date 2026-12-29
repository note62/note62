import Foundation
import VaultKit

/// What the app and its extensions left in the shared container for a vault (docs/10).
public enum SharedLeftovers {
    /// Removes what names something of `vaults`, which cannot be used from this app any more: the folders the window of
    /// the Share extension offers. Of the vaults the app does not remember any more (`remembered` are the others) also
    /// the taps in the widgets and what shortcuts left on a locked device, which nobody will write; a vault that is only
    /// out of reach now may come back and gets them then. What the user shared is not of a vault and stays.
    public static func remove(of vaults: [UUID], remembered: [UUID], in container: URL) {
        SharePlaces.remove(ofVaults: vaults, in: container)
        let forgotten = Set(vaults).subtracting(remembered)
        guard !forgotten.isEmpty else { return }
        let checks: TaskCheckMailbox = mailbox(in: container)
        for entry in checks.pending() {
            guard let check = try? checks.read(entry), forgotten.contains(check.vaultID) else { continue }
            try? checks.remove(entry)
        }
        let records: IntentRecordMailbox = mailbox(in: container)
        for entry in records.pending() {
            guard let record = try? records.read(entry), forgotten.contains(record.vaultID) else { continue }
            try? records.remove(entry)
        }
    }

    /// The vault `from` has the ID `to` now: what shortcuts and the taps in the widgets left for it is written into it
    /// under the new one, and what was shared to one of its folders still goes there. It can run again, and it has to
    /// after it threw: a record left under the old ID would go as one of a removed vault.
    public static func move(from: UUID, to: UUID, in container: URL) throws {
        try move(mailbox(in: container) as IntentRecordMailbox) { record in
            guard record.vaultID == from else { return false }
            record.vaultID = to
            return true
        }
        try move(mailbox(in: container) as TaskCheckMailbox) { check in
            guard check.vaultID == from else { return false }
            check.vaultID = to
            return true
        }
        try move(mailbox(in: container) as ShareClipMailbox) { clip in
            guard clip.vault == from else { return false }
            clip.vault = to
            return true
        }
    }

    /// Writes the records `change` changed back in their place.
    private static func move<Record>(_ records: RecordMailbox<Record>, change: (inout Record) -> Bool) throws {
        for entry in records.pending() {
            var record: Record
            // One that is no record is put aside by the intake.
            do { record = try records.read(entry) } catch is DecodingError { continue }
            if change(&record) { try records.replace(entry, with: record) }
        }
    }

    private static func mailbox<Record: MailboxRecord>(in container: URL) -> RecordMailbox<Record> {
        RecordMailbox(directory: container.appending(path: Record.folderName, directoryHint: .isDirectory))
    }
}
