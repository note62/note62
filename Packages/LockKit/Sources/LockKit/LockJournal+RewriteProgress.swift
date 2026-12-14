import CryptoKit
import Foundation

/// What a locked note looked like (its encrypted file) right before and right after a `rewrite` record was applied to
/// it. Only hashes of the encrypted bytes, never any text. The stamp is what tells, on any device, whether the record
/// was applied to the note already: the text alone cannot (docs/16).
public struct LockRewriteStamp: Sendable, Equatable {
    public var before: String
    public var after: String

    public init(before: String, after: String) {
        self.before = before
        self.after = after
    }

    /// The hash of the bytes of an encrypted note, shortened (it is compared, not trusted).
    public static func hash(of data: Data) -> String {
        SHA256.hash(data: data).prefix(12).map { String(format: "%02x", $0) }.joined()
    }

    var encoded: String { "\(before):\(after)" }

    init?(encoded: String) {
        let parts = encoded.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 2, !parts[0].isEmpty, !parts[1].isEmpty else { return nil }
        self.init(before: String(parts[0]), after: String(parts[1]))
    }

    /// Whether the record that this stamp was written for is in the note whose encrypted file hashes to `current`:
    /// a stamp of a note the record did not change (`before == after`) says it was looked at, and for a note it
    /// changed the file has to be the one that was written. Any other file (the note was edited, or another device
    /// saved its own version) is not known to have the record: it is replayed, which is harmless for a text that has
    /// it already, and never skipped.
    public func isApplied(toNoteWithHash current: String) -> Bool {
        before == after || current == after
    }
}

extension LockJournalStorage {
    /// What this device recorded about the `rewrite` records it applied: record id, then note path.
    func rewriteProgress(by device: String) -> [String: [String: String]] {
        guard LockBytes.isValidKeyID(device),
            let data = try? Data(contentsOf: acksDirectory.appendingPathComponent("\(device).json")),
            let ack = Self.decode(LockJournalAck.self, from: data), ack.version == 1, ack.device == device
        else { return [:] }
        return ack.rewriteProgress ?? [:]
    }

    /// Remembers (merged with what this device recorded before) that records were applied to notes, or are about to
    /// be: written before the encrypted note is replaced, so a crash in between is told from "not applied" by the hash
    /// of the file. Entries of records that no longer exist are dropped.
    public func recordRewriteProgress(_ entries: [String: [String: LockRewriteStamp]], device: String) throws {
        guard LockBytes.isValidKeyID(device) else { throw LockError.invalidKeyID }
        let existing = Set(records().map(\.id))
        var merged = rewriteProgress(by: device).filter { existing.contains($0.key) }
        for (record, notes) in entries where existing.contains(record) {
            for (path, stamp) in notes { merged[record, default: [:]][path] = stamp.encoded }
        }
        let ack = LockJournalAck(
            device: device, processed: acknowledged(by: device).sorted(),
            rewriteProgress: merged.isEmpty ? nil : merged)
        try LockAtomicFile.write(
            try LockKeyStorage.encode(ack), to: acksDirectory.appendingPathComponent("\(device).json"))
    }

    /// What every known device recorded (this one and the others, as the synchronization delivered it), by record id
    /// and note path.
    public func rewriteProgress() -> [String: [String: [LockRewriteStamp]]] {
        var result: [String: [String: [LockRewriteStamp]]] = [:]
        for device in knownDevices() {
            for (record, notes) in rewriteProgress(by: device) {
                for (path, encoded) in notes {
                    guard let stamp = LockRewriteStamp(encoded: encoded) else { continue }
                    result[record, default: [:]][path, default: []].append(stamp)
                }
            }
        }
        return result
    }
}
