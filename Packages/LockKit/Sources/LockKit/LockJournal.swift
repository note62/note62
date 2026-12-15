import Foundation

/// One entry of the transition journal `.note62/lock-journal/` (docs/16, "Synchronizace a historie").
///
/// Every record is a separate file that is never changed after it was written, so two devices that work offline
/// create different files and a synchronization just merges them. A record holds only paths, the direction, the
/// time and the device: never text, never a hash of a content (a hash of a plain text would let anyone who sees the
/// synchronized folder confirm a guess of what a protected note says). The names of protected notes are visible in
/// the vault anyway (`Name.md.n62lock`).
public struct LockJournalRecord: Codable, Sendable, Equatable {
    public static let currentVersion = 1
    /// Most items one record may carry (a protected folder with many notes); a larger set is split into records.
    public static let maximumItems = 5_000

    public enum Kind: String, Codable, Sendable {
        /// Notes and attachments that were locked or unlocked.
        case transition
        /// A rename or move of a plain note or attachment that protected notes could not follow (their text was
        /// not readable): their links are rewritten at the next unlock.
        case rewrite
        /// Withdraws items of an earlier transition record that this device could not finish (the target existed, the
        /// source changed): the other devices must not remove the readable file for it.
        case cancel
    }

    public enum Direction: String, Codable, Sendable {
        /// `Note.md` became `Note.md.n62lock`.
        case lock
        /// `Note.md.n62lock` became `Note.md`.
        case unlock
    }

    public enum Mode: String, Codable, Sendable {
        /// The file was encrypted (or decrypted) in place: `from` is gone, `to` replaces it.
        case inPlace
        /// An encrypted copy for a protected note; the original stays (a shared attachment).
        case copy
    }

    public struct Item: Codable, Sendable, Equatable {
        public var from: String
        public var to: String
        public var mode: Mode
        public var isAttachment: Bool

        /// An in-place lock turns `X` into `X.n62lock`, an in-place unlock the other way round. Anything else is not
        /// what the app writes, so a record that says so (a forged one, for instance) is not trusted.
        func isConsistent(with direction: Direction) -> Bool {
            guard mode == .inPlace else { return true }
            let suffix = "." + LockedFile.pathExtension
            switch direction {
            case .lock: return to == from + suffix
            case .unlock: return from == to + suffix
            }
        }

        public init(from: String, to: String, mode: Mode = .inPlace, isAttachment: Bool = false) {
            self.from = from
            self.to = to
            self.mode = mode
            self.isAttachment = isAttachment
        }
    }

    public struct Rewrite: Codable, Sendable, Equatable {
        public var from: String
        public var to: String

        public init(from: String, to: String) {
            self.from = from
            self.to = to
        }
    }

    public var version: Int
    /// Lower case UUID.
    public var id: String
    public var kind: Kind
    public var time: Date
    /// The device that wrote the record (`[A-Za-z0-9_-]`, at most 64 characters).
    public var device: String
    /// Transitions only.
    public var direction: Direction?
    public var items: [Item]
    /// Rewrites only.
    public var rewrites: [Rewrite]
    /// Cancellations only: the id of the transition record whose `items` are withdrawn.
    public var cancels: String?

    public init(
        id: String = UUID().uuidString.lowercased(), kind: Kind, time: Date, device: String,
        direction: Direction? = nil, items: [Item] = [], rewrites: [Rewrite] = [], cancels: String? = nil
    ) throws {
        self.version = Self.currentVersion
        self.id = id
        self.kind = kind
        self.time = Self.wholeSeconds(time)
        self.device = device
        self.direction = direction
        self.items = items
        self.rewrites = rewrites
        self.cancels = cancels
        try validate()
    }

    /// A record of a transition.
    public static func transition(
        _ direction: Direction, items: [Item], device: String, time: Date = Date()
    ) throws -> LockJournalRecord {
        try LockJournalRecord(kind: .transition, time: time, device: device, direction: direction, items: items)
    }

    /// A record of deferred link rewrites.
    public static func rewrite(
        _ rewrites: [Rewrite], device: String, time: Date = Date()
    ) throws -> LockJournalRecord {
        try LockJournalRecord(kind: .rewrite, time: time, device: device, rewrites: rewrites)
    }

    /// Withdraws `items` of the transition record `record` (they were not finished on this device).
    public static func cancel(
        _ items: [Item], of record: String, device: String, time: Date = Date()
    ) throws -> LockJournalRecord {
        try LockJournalRecord(kind: .cancel, time: time, device: device, items: items, cancels: record)
    }

    /// Decoding validates everything: a damaged or foreign file never becomes a record.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        version = try container.decode(Int.self, forKey: .version)
        id = try container.decode(String.self, forKey: .id)
        kind = try container.decode(Kind.self, forKey: .kind)
        time = Self.wholeSeconds(try container.decode(Date.self, forKey: .time))
        device = try container.decode(String.self, forKey: .device)
        direction = try container.decodeIfPresent(Direction.self, forKey: .direction)
        items = try container.decodeIfPresent([Item].self, forKey: .items) ?? []
        rewrites = try container.decodeIfPresent([Rewrite].self, forKey: .rewrites) ?? []
        cancels = try container.decodeIfPresent(String.self, forKey: .cancels)
        try validate()
    }

    private enum CodingKeys: String, CodingKey {
        case version, id, kind, time, device, direction, items, rewrites, cancels
    }

    /// The file name and the stored time have a resolution of one second.
    static func wholeSeconds(_ date: Date) -> Date {
        Date(timeIntervalSince1970: date.timeIntervalSince1970.rounded(.down))
    }

    private func validate() throws {
        guard version == Self.currentVersion else { throw LockError.invalidKeyFile("journal version") }
        guard LockBytes.isValidKeyID(device), UUID(uuidString: id) != nil, id == id.lowercased() else {
            throw LockError.invalidKeyFile("journal record")
        }
        switch kind {
        case .transition:
            guard direction != nil, !items.isEmpty, items.count <= Self.maximumItems, rewrites.isEmpty, cancels == nil,
                items.allSatisfy({
                    Self.isSafe($0.from) && Self.isSafe($0.to) && $0.from != $0.to
                        && $0.isConsistent(with: direction ?? .lock)
                })
            else { throw LockError.invalidKeyFile("journal transition") }
        case .rewrite:
            guard direction == nil, items.isEmpty, !rewrites.isEmpty, rewrites.count <= Self.maximumItems,
                cancels == nil,
                rewrites.allSatisfy({ Self.isSafe($0.from) && Self.isSafe($0.to) && $0.from != $0.to })
            else { throw LockError.invalidKeyFile("journal rewrite") }
        case .cancel:
            guard direction == nil, !items.isEmpty, items.count <= Self.maximumItems, rewrites.isEmpty,
                let target = cancels, UUID(uuidString: target) != nil, target == target.lowercased(),
                items.allSatisfy({ Self.isSafe($0.from) && Self.isSafe($0.to) && $0.from != $0.to })
            else { throw LockError.invalidKeyFile("journal cancellation") }
        }
    }

    /// A vault-relative path that stays inside the vault and outside `.note62/`.
    static func isSafe(_ path: String) -> Bool {
        guard !path.isEmpty, path.utf8.count <= 2048, !path.contains("\u{0}"), !path.hasPrefix("/") else {
            return false
        }
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        guard !parts.contains(where: { $0.isEmpty || $0 == "." || $0 == ".." }) else { return false }
        return parts[0].lowercased() != ".note62"
    }
}

extension LockJournalRecord {
    /// The folder of the journal inside the vault, relative to its root (not reachable through the vault API).
    public static let folderPath = ".note62/lock-journal"

    /// The vault-relative path of the record file (`.note62/lock-journal/<time>-<device>-<id>.json`).
    public var relativePath: String { "\(Self.folderPath)/\(LockJournalStorage.fileName(for: self))" }

    /// Decodes and validates the content of a record file; `nil` for anything that is not a valid record, or when
    /// `path` is not the path the record belongs to (a misnamed file is not trusted).
    public static func decode(_ data: Data, at path: String) -> LockJournalRecord? {
        guard let record = LockJournalStorage.decode(LockJournalRecord.self, from: data), record.relativePath == path
        else { return nil }
        return record
    }
}

/// The acknowledgement files, for a synchronizer that sees only paths and bytes.
public enum LockJournalAcks {
    /// `.note62/lock-journal/acks/<device>.json`
    public static func path(device: String) -> String { "\(LockJournalRecord.folderPath)/acks/\(device).json" }

    /// The ids `device` has processed according to the content of its acknowledgement file (none when it is not valid).
    public static func processed(in data: Data, device: String) -> Set<String> {
        guard let ack = LockJournalStorage.decode(LockJournalAck.self, from: data), ack.version == 1,
            ack.device == device
        else { return [] }
        return Set(ack.processed)
    }

    /// The content of the acknowledgement file of `device` after it also processed `adding` (merged with `existing`,
    /// the current content of the file, if any; ids of records that are not in `records` are dropped).
    public static func updated(
        _ existing: Data?, device: String, adding: Set<String>, records: Set<String>
    ) throws -> Data {
        guard LockBytes.isValidKeyID(device) else { throw LockError.invalidKeyID }
        var processed = Set<String>()
        if let existing, let ack = LockJournalStorage.decode(LockJournalAck.self, from: existing) {
            if ack.version == 1 && ack.device == device { processed = Set(ack.processed) }
        }
        var progress: [String: [String: String]]?
        if let existing, let ack = LockJournalStorage.decode(LockJournalAck.self, from: existing) {
            if ack.version == 1 && ack.device == device {
                progress = ack.rewriteProgress?.filter { records.contains($0.key) }
            }
        }
        let merged = processed.union(adding).intersection(records)
        return try LockKeyStorage.encode(
            LockJournalAck(device: device, processed: merged.sorted(), rewriteProgress: progress))
    }
}

/// A transition of this device that was begun and not finished (`.note62/lock-pending/<id>.json`, not synchronized).
public struct LockPendingMark: Codable, Sendable, Equatable {
    public var record: LockJournalRecord
    /// The targets (`to`) that existed before the transition started.
    public var existingTargets: [String]
    /// The operation this record is a part of: a large operation is split into several records, and what belongs
    /// together (a copy of a shared attachment and the notes that link to it) may be in different parts.
    public var operation: String?
    /// The position of the record in its operation (the recovery goes in this order).
    public var part: Int?
    /// What the transition wrote, by target (`to`): size, modification time and identity of the file right after it
    /// was written and verified. A recovery removes a target only when it still looks exactly like this (no content
    /// of any note is stored here, only the look of the file).
    public var published: [String: LockFileStamp]?
    /// The readable attachments each note of the transition linked to when it was planned, by note path (paths only,
    /// no content). A recovery encrypts a note only if it links to nothing else that is readable.
    public var covered: [String: [String]]?

    public init(
        record: LockJournalRecord, existingTargets: [String], operation: String? = nil, part: Int? = nil,
        published: [String: LockFileStamp]? = nil, covered: [String: [String]]? = nil
    ) {
        self.record = record
        self.existingTargets = existingTargets
        self.operation = operation
        self.part = part
        self.published = published
        self.covered = covered
    }
}

/// How a file looks: size, modification time (nanoseconds) and inode. A different content, a save by an editor and a
/// replacement of the file all change at least one of them.
public struct LockFileStamp: Codable, Sendable, Equatable {
    public var size: Int64
    public var modified: Int64
    public var inode: UInt64

    public init(size: Int64, modified: Int64, inode: UInt64) {
        self.size = size
        self.modified = modified
        self.inode = inode
    }

    /// The stamp of the regular file at `url`, `nil` when there is none.
    public static func of(_ url: URL) -> LockFileStamp? {
        var info = stat()
        guard lstat(url.path, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else { return nil }
        #if canImport(Darwin)
        let time = info.st_mtimespec
        #else
        let time = info.st_mtim
        #endif
        let seconds = Int64(time.tv_sec)
        let nanoseconds = Int64(time.tv_nsec)
        return LockFileStamp(
            size: Int64(info.st_size), modified: seconds * 1_000_000_000 + nanoseconds,
            inode: UInt64(info.st_ino))
    }
}

/// The processed-records list of one device (`.note62/lock-journal/acks/<device>.json`). Only its own device writes
/// it, so it never conflicts. It is what lets a record be removed once every known device has seen it.
struct LockJournalAck: Codable, Equatable {
    var version = 1
    var device: String
    var processed: [String]
    /// Which `rewrite` records were applied to which locked notes (record id, then note path, then a stamp of the
    /// note before and after, see ``LockRewriteStamp``). Absent when the device kept none.
    var rewriteProgress: [String: [String: String]]?
}

/// The journal of a vault on disk. Records are written exclusively (never over an existing file); an in-flight
/// transition of this device is kept in `.note62/lock-pending/` (not synchronized) until it is finished, so a crash
/// in the middle can be completed or rolled back at the next start.
public struct LockJournalStorage: Sendable {
    public let vaultRoot: URL

    /// Records older than this are removed once every known device has processed them (docs/16).
    public static let retention: TimeInterval = 90 * 24 * 3600
    /// A record older than this goes even when a known device never processed it: a device that has disappeared
    /// for good must not keep the journal growing forever.
    public static let hardRetention: TimeInterval = 365 * 24 * 3600

    /// Items per record: a larger operation is split into several records (tests lower it).
    public let chunkSize: Int

    public init(vaultRoot: URL, chunkSize: Int = 1000) {
        self.vaultRoot = vaultRoot
        self.chunkSize = max(1, chunkSize)
    }

    var directory: URL { vaultRoot.appendingPathComponent(".note62/lock-journal", isDirectory: true) }
    var acksDirectory: URL { directory.appendingPathComponent("acks", isDirectory: true) }
    var pendingDirectory: URL { vaultRoot.appendingPathComponent(".note62/lock-pending", isDirectory: true) }

    /// `<time>-<device>-<uuid>.json`, the time as `20261212T101500Z` so the names sort by time.
    public static func fileName(for record: LockJournalRecord) -> String {
        "\(stamp(record.time))-\(record.device)-\(record.id).json"
    }

    static func stamp(_ date: Date) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .gmt
        let parts = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        return String(
            format: "%04d%02d%02dT%02d%02d%02dZ", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0, parts.hour ?? 0,
            parts.minute ?? 0, parts.second ?? 0)
    }

    // MARK: Records

    /// Writes the record as a new file. Throws when a file of that name exists (a record is never replaced).
    @discardableResult
    public func append(_ record: LockJournalRecord) throws -> URL {
        let url = directory.appendingPathComponent(Self.fileName(for: record))
        try Self.createExclusively(try LockKeyStorage.encode(record), at: url)
        return url
    }

    /// All valid records, oldest first. A damaged, foreign or misnamed file is skipped: it must not stop the others.
    public func records() -> [LockJournalRecord] {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: directory.path) else { return [] }
        var result: [LockJournalRecord] = []
        for name in names.sorted() where name.hasSuffix(".json") && !name.hasPrefix(".") {
            guard let data = try? Data(contentsOf: directory.appendingPathComponent(name)),
                let record = Self.decode(LockJournalRecord.self, from: data),
                name == Self.fileName(for: record)
            else { continue }
            result.append(record)
        }
        return result.sorted { ($0.time, $0.id) < ($1.time, $1.id) }
    }

    /// The time for a record written now: never earlier than one second after the newest record this device sees, so
    /// a lock and the unlock that follows it in the same second (or a clock that went back) keep their causal order
    /// instead of leaving it to the random id.
    public func causalTime(now: Date = Date()) -> Date {
        let newest = records().last?.time
        guard let newest, newest >= LockJournalRecord.wholeSeconds(now) else { return now }
        return newest.addingTimeInterval(1)
    }

    /// Removes a record this device wrote and that did not take effect (a transition that could not begin whole).
    public func discard(_ record: LockJournalRecord) {
        try? FileManager.default.removeItem(at: directory.appendingPathComponent(Self.fileName(for: record)))
    }

    public func record(id: String) -> LockJournalRecord? {
        records().first { $0.id == id }
    }

    // MARK: Acknowledgements and clean-up

    /// Remembers that `device` has processed the records, merged with its earlier ones minus records now gone.
    public func acknowledge(_ ids: Set<String>, device: String) throws {
        guard LockBytes.isValidKeyID(device) else { throw LockError.invalidKeyID }
        try Self.acknowledgementWrites.withLock { try writeAcknowledgement(ids, device: device) }
    }

    private func writeAcknowledgement(_ ids: Set<String>, device: String) throws {
        let existing = recordsIfComplete().map { Set($0.map(\.id)) }  // nil: a record unreadable, nothing dropped
        let current = try existingAcknowledgement(by: device)  // throws rather than replace an unreadable one
        let merged = Set(current?.processed ?? []).union(ids).filter { existing?.contains($0) ?? true }
        let progress = (current?.rewriteProgress ?? [:]).filter { existing?.contains($0.key) ?? true }
        let ack = LockJournalAck(
            device: device, processed: merged.sorted(), rewriteProgress: progress.isEmpty ? nil : progress)
        try LockAtomicFile.write(
            try LockKeyStorage.encode(ack), to: acksDirectory.appendingPathComponent("\(device).json"))
    }

    /// The ids `device` has processed.
    public func acknowledged(by device: String) -> Set<String> {
        guard LockBytes.isValidKeyID(device),
            let data = try? Data(contentsOf: acksDirectory.appendingPathComponent("\(device).json")),
            let ack = Self.decode(LockJournalAck.self, from: data), ack.version == 1, ack.device == device
        else { return [] }
        return Set(ack.processed)
    }

    /// Devices that left a trace in the journal: they wrote a record or an acknowledgement.
    public func knownDevices() -> Set<String> {
        var devices = Set(records().map(\.device))
        let names = (try? FileManager.default.contentsOfDirectory(atPath: acksDirectory.path)) ?? []
        for name in names where name.hasSuffix(".json") && !name.hasPrefix(".") {
            let device = String(name.dropLast(5))
            if LockBytes.isValidKeyID(device) { devices.insert(device) }
        }
        return devices
    }

    /// Removes the records that are older than ``retention`` and that every known device has processed (the device
    /// that wrote a transition has, by definition; a `rewrite` also needs the acknowledgement of its author). Returns the
    /// number of removed records.
    @discardableResult
    public func prune(now: Date = Date()) throws -> Int {
        let devices = knownDevices()
        let acks = Dictionary(uniqueKeysWithValues: devices.map { ($0, acknowledged(by: $0)) })
        var removed = 0
        for record in records() where now.timeIntervalSince(record.time) > Self.retention {
            // The device that wrote a transition has done it. A rewrite is replayed on the locked notes at an unlock,
            // by every device, the one that wrote it included.
            let processedByAll = devices.allSatisfy {
                ($0 == record.device && record.kind != .rewrite) || acks[$0]?.contains(record.id) == true
            }
            guard processedByAll || now.timeIntervalSince(record.time) > Self.hardRetention else { continue }
            let url = directory.appendingPathComponent(Self.fileName(for: record))
            do { try FileManager.default.removeItem(at: url) } catch { throw LockError.io("cannot remove a record") }
            removed += 1
        }
        return removed
    }

    // MARK: In-flight transitions of this device

    /// Notes that the transition of `record` is going to change files. Written before the record itself and before
    /// the first file is touched. `existingTargets` are the targets (`to`) that already existed before the transition:
    /// a crash recovery never removes those, because this transition did not create them.
    public func beginPending(
        _ record: LockJournalRecord, existingTargets: Set<String> = [], operation: String? = nil, part: Int = 0,
        covered: [String: [String]]? = nil
    ) throws {
        let url = pendingDirectory.appendingPathComponent("\(record.id).json")
        let mark = LockPendingMark(
            record: record, existingTargets: existingTargets.sorted(), operation: operation, part: part,
            covered: covered)
        try LockAtomicFile.write(try LockKeyStorage.encode(mark), to: url)
    }

    /// Remembers how the file `path` (a target of the pending transition `id`) looked right after the transition
    /// wrote it. Does nothing when the mark is gone or the file cannot be looked at.
    public func recordPublished(id: String, path: String, file: URL) {
        let url = pendingDirectory.appendingPathComponent("\(id.lowercased()).json")
        guard let stamp = LockFileStamp.of(file), let data = try? Data(contentsOf: url),
            var mark = Self.decode(LockPendingMark.self, from: data), mark.record.id == id.lowercased()
        else { return }
        var published = mark.published ?? [:]
        published[path] = stamp
        mark.published = published
        if let encoded = try? LockKeyStorage.encode(mark) { try? LockAtomicFile.write(encoded, to: url) }
    }

    /// The transitions that were begun and not finished (the app was closed or crashed in the middle).
    public func pending() -> [LockPendingMark] {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: pendingDirectory.path) else { return [] }
        var result: [LockPendingMark] = []
        for name in names.sorted() where name.hasSuffix(".json") && !name.hasPrefix(".") {
            guard let data = try? Data(contentsOf: pendingDirectory.appendingPathComponent(name)),
                let mark = Self.decode(LockPendingMark.self, from: data), name == "\(mark.record.id).json"
            else { continue }
            result.append(mark)
        }
        return result.sorted {
            ($0.record.time, $0.part ?? 0, $0.record.id) < ($1.record.time, $1.part ?? 0, $1.record.id)
        }
    }

    /// The transition is finished (or rolled back).
    public func finishPending(id: String) {
        guard UUID(uuidString: id) != nil else { return }
        try? FileManager.default.removeItem(at: pendingDirectory.appendingPathComponent("\(id.lowercased()).json"))
    }

    // MARK: Running transitions and recovery

    /// What a running transition or a recovery holds: an advisory `flock(2)` on `.note62/lock-transition.lock`. The
    /// kernel ties it to the open file, so it works between the windows of one app (each has its own session), between
    /// processes (another instance, a command line tool) and it is released when the holder dies: a pending mark
    /// that nobody holds the lock for is a leftover of an interrupted run.
    public final class TransitionHold: @unchecked Sendable {
        private let lock = NSLock()
        private var descriptor: Int32

        fileprivate init(descriptor: Int32) { self.descriptor = descriptor }

        deinit { release() }

        /// Lets go of the lock (once).
        public func release() {
            lock.lock()
            defer { lock.unlock() }
            guard descriptor >= 0 else { return }
            flock(descriptor, LOCK_UN)
            close(descriptor)
            descriptor = -1
        }
    }

    private func openTransitionLock() -> Int32? {
        let folder = vaultRoot.appendingPathComponent(".note62", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let descriptor = open(folder.appendingPathComponent("lock-transition.lock").path, O_RDWR | O_CREAT, 0o600)
        return descriptor >= 0 ? descriptor : nil
    }

    /// Marks a transition as running for as long as the result is held; waits while a recovery runs. Many
    /// transitions can run side by side (shared lock). `nil` when the lock cannot be taken (no lock support): the
    /// recovery cannot take it either then, so it does not run.
    public func holdTransition() -> TransitionHold? {
        guard let descriptor = openTransitionLock() else { return nil }
        while flock(descriptor, LOCK_SH) != 0 {
            if errno != EINTR {
                close(descriptor)
                return nil
            }
        }
        return TransitionHold(descriptor: descriptor)
    }

    /// The exclusive hold a recovery needs: `nil` while any transition (of this app, another window, another
    /// process) runs or another recovery goes on, and when the lock cannot be taken at all.
    public func holdRecovery() -> TransitionHold? {
        guard let descriptor = openTransitionLock() else { return nil }
        while flock(descriptor, LOCK_EX | LOCK_NB) != 0 {
            if errno != EINTR {
                close(descriptor)
                return nil
            }
        }
        return TransitionHold(descriptor: descriptor)
    }

    // MARK: Helpers

    static func decode<T: Decodable>(_ type: T.Type, from data: Data) -> T? {
        // swift-foundation's JSONDecoder traps on invalid UTF-8 (seen on Linux), so reject it first.
        guard String(bytes: data, encoding: .utf8) != nil else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(type, from: data)
    }

    /// Writes a temporary file and publishes it with a hard link, which fails when the name is taken: the content
    /// is complete when the name appears and an existing record is never replaced.
    static func createExclusively(_ data: Data, at url: URL) throws {
        let directory = url.deletingLastPathComponent()
        let manager = FileManager.default
        do { try manager.createDirectory(at: directory, withIntermediateDirectories: true) } catch {
            throw LockError.io("cannot create \(directory.lastPathComponent)")
        }
        let temporary = directory.appendingPathComponent(".\(UUID().uuidString).tmp")
        guard manager.createFile(atPath: temporary.path, contents: nil, attributes: [.posixPermissions: 0o600]) else {
            throw LockError.io("cannot create temporary file")
        }
        defer { try? manager.removeItem(at: temporary) }
        do {
            let handle = try FileHandle(forWritingTo: temporary)
            defer { try? handle.close() }
            try handle.write(contentsOf: data)
            try handle.synchronize()
        } catch {
            throw LockError.io("cannot write \(url.lastPathComponent)")
        }
        if link(temporary.path, url.path) != 0 {
            if errno == EEXIST { throw LockError.io("\(url.lastPathComponent) exists") }
            // A file system without hard links: the name carries a UUID, so a plain check is enough.
            guard !manager.fileExists(atPath: url.path), rename(temporary.path, url.path) == 0 else {
                throw LockError.io("cannot publish \(url.lastPathComponent)")
            }
        }
    }
}
