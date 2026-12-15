import Foundation

#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif

/// What a locked note looked like (its encrypted file) right before and right after a `rewrite` record was applied to
/// it. Only hashes of the encrypted bytes, never any text. The stamp is what tells, on any device, whether the record
/// was applied to the note already: the text alone cannot (docs/16).
public struct LockRewriteStamp: Sendable, Equatable {
    public var before: String
    public var after: String
    /// Older files of the note that have the record as well: the file the note had before a later write that kept
    /// the record in its text (`carriedRewriteProgress`), so a stop between the stamp and the write leaves it known.
    public var alsoAfter: [String]

    public init(before: String, after: String, alsoAfter: [String] = []) {
        self.before = before
        self.after = after
        self.alsoAfter = alsoAfter
    }

    /// The hash of the bytes of an encrypted note, shortened (it is compared, not trusted).
    public static func hash(of data: Data) -> String {
        SHA256.hash(data: data).prefix(12).map { String(format: "%02x", $0) }.joined()
    }

    var encoded: String {
        alsoAfter.isEmpty ? "\(before):\(after)" : "\(before):\(after):\(alsoAfter.joined(separator: ","))"
    }

    init?(encoded: String) {
        let parts = encoded.split(separator: ":", omittingEmptySubsequences: false)
        guard (2...3).contains(parts.count), !parts[0].isEmpty, !parts[1].isEmpty else { return nil }
        let also = parts.count == 3 ? parts[2].split(separator: ",").map(String.init) : []
        self.init(before: String(parts[0]), after: String(parts[1]), alsoAfter: also)
    }

    /// Whether the record that this stamp was written for is in the note whose encrypted file hashes to `current`:
    /// the file has to be one the stamp names, the one that was written or, for a note the record did not change
    /// (`before == after`), the one that was looked at. Any other file (the note was edited, or another device saved
    /// its own version, also of a note that was only looked at) is not known to have the record: it is replayed, which
    /// is harmless for a text that has it already, and never skipped.
    public func isApplied(toNoteWithHash current: String) -> Bool {
        names(fileWithHash: current)
    }

    /// The stamp of a new file (`before` is `new`, written before the file) keeps the files `previous` names: when the
    /// new file is not published after all (its path is taken, a stop), the file that stays there keeps its record.
    /// Any other stamp replaces the previous one (a carry names the file before itself).
    func keepingFiles(of previous: LockRewriteStamp?) -> LockRewriteStamp {
        guard before == Self.newFile, let previous else { return self }
        let kept = ([previous.after] + previous.alsoAfter).filter { $0 != after && $0 != Self.newFile }
        var seen = Set<String>()
        let also = (alsoAfter + kept).filter { seen.insert($0).inserted }.prefix(4)
        return LockRewriteStamp(before: before, after: after, alsoAfter: Array(also))
    }

    /// `before` of the stamp of a file that was created with the record in its text.
    public static let newFile = "new"

    /// Whether the stamp names the encrypted file with the hash `current` (the file it wrote or kept, also an unchanged
    /// one, or the one before the last carry).
    func names(fileWithHash current: String) -> Bool {
        current == after || alsoAfter.contains(current)
    }
}

extension LockJournalStorage {
    /// The acknowledgement file is read, merged and written again by the acknowledgement and by the progress of the
    /// rewrites (an editor save carries stamps over while a pass acknowledges): one at a time, so neither writes over
    /// what the other has just written. One lock for the process: every vault and window goes through it.
    static let acknowledgementWrites = NSLock()

    /// Runs `body` while no acknowledgement or rewrite progress of this process is written: for a writer of the
    /// acknowledgement file outside this type (the synchronization, which compares and replaces it), so that a stamp
    /// written meanwhile is not replaced by an older merge.
    public static func whileAcknowledgementsWait<T>(_ body: () throws -> T) rethrows -> T {
        try acknowledgementWrites.withLock(body)
    }

    /// The acknowledgement file of `device` that a write merges with: `nil` when there is none yet; an error when it is
    /// there but cannot be read or decoded (written over, it would lose the records and stamps it holds).
    func existingAcknowledgement(by device: String) throws -> LockJournalAck? {
        let url = acksDirectory.appendingPathComponent("\(device).json")
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        guard let data = try? Data(contentsOf: url), let ack = Self.decode(LockJournalAck.self, from: data),
            ack.version == 1, ack.device == device
        else { throw LockError.io("the acknowledgement of this device cannot be read") }
        return ack
    }

    /// What `device` recorded about the `rewrite` records it applied: record id, then note path. Empty without an
    /// acknowledgement file; an error when the file is there but cannot be read or decoded.
    func rewriteProgress(by device: String) throws -> [String: [String: String]] {
        guard LockBytes.isValidKeyID(device) else { return [:] }
        let url = acksDirectory.appendingPathComponent("\(device).json")
        guard FileManager.default.fileExists(atPath: url.path) else { return [:] }
        guard let data = try? Data(contentsOf: url), let ack = Self.decode(LockJournalAck.self, from: data),
            ack.version == 1, ack.device == device
        else { throw LockError.io("the acknowledgement of \(device) cannot be read") }
        return ack.rewriteProgress ?? [:]
    }

    /// Remembers (merged with what this device recorded before) that records were applied to notes, or are about to
    /// be: written before the encrypted note is replaced, so a crash in between is told from "not applied" by the hash
    /// of the file. Entries of records that no longer exist are dropped (only when every record could be read).
    public func recordRewriteProgress(_ entries: [String: [String: LockRewriteStamp]], device: String) throws {
        guard LockBytes.isValidKeyID(device) else { throw LockError.invalidKeyID }
        try Self.acknowledgementWrites.withLock { try writeRewriteProgress(entries, device: device) }
    }

    private func writeRewriteProgress(_ entries: [String: [String: LockRewriteStamp]], device: String) throws {
        // Only a complete read of the journal shows that a record is gone: an entry of a record that cannot be read
        // now is kept (dropping it would replay the record on a note that already has it).
        let existing = recordsIfComplete().map { Set($0.map(\.id)) }
        let current = try existingAcknowledgement(by: device)  // an unreadable one is not replaced by a partial one
        var merged = (current?.rewriteProgress ?? [:]).filter { existing?.contains($0.key) ?? true }
        for (record, notes) in entries where existing?.contains(record) ?? true {
            for (path, stamp) in notes {
                let previous = merged[record]?[path].flatMap(LockRewriteStamp.init(encoded:))
                merged[record, default: [:]][path] = stamp.keepingFiles(of: previous).encoded
            }
        }
        let ack = LockJournalAck(
            device: device, processed: (current?.processed ?? []).sorted(),
            rewriteProgress: merged.isEmpty ? nil : merged)
        try LockAtomicFile.write(
            try LockKeyStorage.encode(ack), to: acksDirectory.appendingPathComponent("\(device).json"))
    }

    /// The stamps that a write of a locked note has to carry over: the note had the file with the hash `old` and gets
    /// the file with the hash `new` from text that has the same records applied (a later rewrite, a save of the note
    /// in the editor). Every record that the file `old` had (by a stamp of any device) gets a stamp of this device for
    /// the new file, so it is not applied a second time on top of the later changes (docs/16).
    /// Throws when an acknowledgement cannot be read: the stamps it holds would not be carried.
    public func carriedRewriteProgress(from old: String, to new: String) throws -> [String: [String: Stamp]] {
        var carried: [String: [String: Stamp]] = [:]
        guard let progress = rewriteProgressIfComplete() else { throw LockError.io("an acknowledgement is unreadable") }
        for (record, notes) in progress {
            for (path, stamps) in notes {
                guard let stamp = stamps.first(where: { $0.names(fileWithHash: old) }) else { continue }
                carried[record, default: [:]][path] = LockRewriteStamp(
                    before: stamp.before, after: new, alsoAfter: [old])
            }
        }
        return carried
    }

    /// The records that some note's progress counts as applied to the file with hash `hash` (any path, any device):
    /// a copy made from the text of that file has them too. A stamp of a note that was only looked at names its file
    /// as well and is carried over by the saves like any other, so it holds for that file and the ones saved from it.
    public func rewritesApplied(toFileWithHash hash: String) -> [String] {
        rewriteProgress().compactMap { record, notes in
            notes.values.contains { $0.contains { $0.names(fileWithHash: hash) } } ? record : nil
        }
    }

    /// Writes `carriedRewriteProgress`. Called before the new file replaces the old one.
    public func carryRewriteProgress(from old: String, to new: String, device: String) throws {
        let carried = try carriedRewriteProgress(from: old, to: new)
        if !carried.isEmpty { try recordRewriteProgress(carried, device: device) }
    }

    /// What every known device recorded (this one and the others, as the synchronization delivered it), by record id
    /// and note path. An acknowledgement that cannot be read is left out: see ``rewriteProgressIfComplete()``.
    public func rewriteProgress() -> [String: [String: [LockRewriteStamp]]] {
        rewriteProgress(complete: false) ?? [:]
    }

    /// ``rewriteProgress()``, or `nil` when an acknowledgement file is there but cannot be read: its stamps would be
    /// taken for missing ones, and a record a note already has would be replayed on it.
    public func rewriteProgressIfComplete() -> [String: [String: [LockRewriteStamp]]]? {
        rewriteProgress(complete: true)
    }

    private func rewriteProgress(complete: Bool) -> [String: [String: [LockRewriteStamp]]]? {
        var result: [String: [String: [LockRewriteStamp]]] = [:]
        for device in knownDevices() {
            let notesByRecord: [String: [String: String]]
            do {
                notesByRecord = try rewriteProgress(by: device)
            } catch {
                if complete { return nil }
                continue
            }
            for (record, notes) in notesByRecord {
                for (path, encoded) in notes {
                    guard let stamp = LockRewriteStamp(encoded: encoded) else { continue }
                    result[record, default: [:]][path, default: []].append(stamp)
                }
            }
        }
        return result
    }
}

extension LockJournalStorage {
    public typealias Stamp = LockRewriteStamp

    /// The records, or `nil` when some could not be read (the folder cannot be listed, a record file cannot be read or
    /// decoded): a caller that must know every `rewrite` record does not take a partial list for the whole one.
    public func recordsIfComplete() -> [LockJournalRecord]? {
        let manager = FileManager.default
        var isFolder: ObjCBool = false
        guard manager.fileExists(atPath: directory.path, isDirectory: &isFolder) else { return [] }
        guard isFolder.boolValue, let names = try? manager.contentsOfDirectory(atPath: directory.path) else {
            return nil
        }
        var result: [LockJournalRecord] = []
        for name in names.sorted() where name.hasSuffix(".json") && !name.hasPrefix(".") {
            guard let data = try? Data(contentsOf: directory.appendingPathComponent(name)),
                let record = Self.decode(LockJournalRecord.self, from: data)
            else { return nil }
            guard name == Self.fileName(for: record) else { continue }
            result.append(record)
        }
        return result.sorted { ($0.time, $0.id) < ($1.time, $1.id) }
    }
}

extension LockJournalAcks {
    /// Every record id the acknowledgement file of `device` names: processed records and records with rewrite progress
    /// (none when it is not valid).
    public static func mentioned(in data: Data?, device: String) -> Set<String> {
        guard let data, let ack = LockJournalStorage.decode(LockJournalAck.self, from: data), ack.version == 1,
            ack.device == device
        else { return [] }
        return Set(ack.processed).union(ack.rewriteProgress.map { Array($0.keys) } ?? [])
    }
}
