import Foundation

#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

/// When each item got into the trash. The change time of a file is no help: moving a folder does not change the
/// files in it, and some file systems (FAT, exFAT) have no change time at all. The ledger is local state of the
/// device (`.trash/` is never synchronized).
///
/// Two files in the root of `.trash/` (their names are always taken, see ``isReserved(_:)``):
/// - `.trash-times.json`: the snapshot, rewritten atomically only when the trash is listed.
/// - `.trash-times.log`: one JSON line per item that went to the trash, **appended** by `Vault.moveToTrash` (so
///   trashing many files one by one costs one small write each, not a rewrite of the whole snapshot). The next
///   listing folds it into the snapshot.
///
/// The rule: `trashedAt = max(moved, seen)`. `moved` is the moment noted for the nearest folder of the path
/// (or the path itself) that went to the trash as an item; `seen` is the moment this very path was first listed (or
/// went to the trash itself). A file that came into an old trashed folder later, without a note of its own, is
/// first seen later than the folder was moved, so it never inherits the older moment. Whatever goes wrong (a note
/// that could not be written, a lock that was not taken, a name written in another letter case, a ledger of a
/// newer version) can only make an item look newer, never older: it is emptied later, never sooner.
///
/// Keys are paths below the vault root in the folded form (`VaultPath.folded`), so letter case and Unicode
/// normalization do not matter. Every record carries the identity of the item it was made for (device, inode and,
/// for a file, its modification time); when the listing finds another thing at the path, the record is dropped and
/// the path is first seen now. A record is also dropped (a line "forget" in the log) when the item is deleted or
/// restored. Every line of the log starts with a newline, so a line cut short by a crash cannot swallow the
/// next one, and a line that cannot be read is skipped.
///
/// The clock: a record is made with the clock of the caller. If that clock was set back, things trashed
/// meanwhile look older than they are, by as much as the clock was off, and are emptied that much sooner; what was
/// recorded earlier is never made newer or older by it (a later moment always wins).
struct TrashLedger: Equatable {
    static let fileName = ".trash-times.json"
    static let logName = ".trash-times.log"
    /// The folder with the marks of the journals in the trash (`TrashedJournals.swift`).
    static let journalsName = ".trash-journals"
    static let formatVersion = 1

    /// Names in the root of the trash that are never an item: they are not listed, restored or deleted, and
    /// ``Vault/moveToTrash(_:at:)`` never gives them to a trashed file.
    static func isReserved(_ name: String) -> Bool {
        let folded = VaultPath.folded(name)
        return folded == fileName || folded == logName || folded == journalsName
    }

    private struct Header: Codable {
        var version: Int
    }

    /// What a record was made for. `stamp` is the modification time of a file in nanoseconds and 0 for a folder
    /// (whose time changes whenever something is put into it).
    struct Identity: Equatable, Codable {
        var device: UInt64
        var inode: UInt64
        var stamp: Int64

        /// Several items whose paths fold to one key (a file system that tells `a.md` from `A.md`) have one
        /// record between them: it is made for the whole group, so it matches neither of them alone, and a
        /// group that changes (an item added or gone) starts again from the moment it is next seen. The order
        /// of the items does not matter.
        func combined(with other: Identity) -> Identity {
            Identity(device: device ^ other.device, inode: inode &+ other.inode, stamp: stamp &+ other.stamp)
        }
    }

    struct Record: Equatable, Codable {
        var time: Double
        var identity: Identity
        /// The path the item had before it was trashed (below the vault root), when it went to the trash through
        /// ``Vault/moveToTrash(_:at:)``. The name in the trash can differ from it (a numeric suffix added because
        /// the name was taken); items trashed by older versions have none.
        var origin: String?
    }

    private struct Stored: Codable {
        var version = TrashLedger.formatVersion
        var moved: [String: Record] = [:]
        var seen: [String: Record] = [:]
    }

    private struct LogLine: Codable {
        var path: String
        var time: Double?
        var identity: Identity?
        var origin: String?
        /// The item is gone (deleted or restored): forget the path and everything below it.
        var forget: Bool?

        private enum CodingKeys: String, CodingKey {
            case path = "p"
            case time = "t"
            case identity = "i"
            case origin = "o"
            case forget = "x"
        }
    }

    private(set) var moved: [String: Record] = [:]
    private(set) var seen: [String: Record] = [:]
    /// The snapshot was written by a newer version: it is read as unknown and never written over.
    private(set) var isForeign = false
    /// A file of the ledger is there and could not be read, so this ledger may miss notes: it is never written over.
    var isIncomplete = false
    /// How many bytes of the log this ledger was built from (see ``Vault/storeTrashLedger(_:)``).
    private(set) var logBytes = 0

    init() {}

    /// A snapshot or a log that cannot be read is an empty one; a snapshot of another version is "foreign".
    init(snapshot: Data?, log: Data?) {
        if let snapshot {
            let header = try? JSONDecoder().decode(Header.self, from: snapshot)
            if let version = header?.version, version != Self.formatVersion {
                isForeign = true
                return
            }
            if let stored = try? JSONDecoder().decode(Stored.self, from: snapshot) {
                moved = stored.moved
                seen = stored.seen
            }
        }
        guard let log else { return }
        logBytes = log.count
        // A forgetting must not cost a pass over every record (a thousand deletions would read the ledger a
        // million times): while the log is replayed the keys are indexed by every folder above them.
        var below: [String: Set<String>] = [:]
        for key in Set(moved.keys).union(seen.keys) { Self.index(key, in: &below) }
        let decoder = JSONDecoder()
        for line in log.split(separator: UInt8(ascii: "\n")) {
            guard let entry = try? decoder.decode(LogLine.self, from: Data(line)) else { continue }
            if entry.forget == true {
                forget(entry.path, below: &below)
            } else if let time = entry.time, let identity = entry.identity {
                note(entry.path, at: time, identity: identity, origin: entry.origin)
                Self.index(entry.path, in: &below)
            }
        }
    }

    /// The folder of a folded key (nil for a top-level one). Works on Unicode scalars: a `/` followed by a combining
    /// mark is one `Character` and would not be found as a slash.
    static func parentKey(of key: String) -> String? {
        guard let slash = key.unicodeScalars.lastIndex(of: "/") else { return nil }
        return String(key.unicodeScalars[..<slash])
    }

    /// Whether `key` lies below `path` (by scalars, for the same reason).
    static func key(_ key: String, isBelow path: String) -> Bool {
        key.unicodeScalars.starts(with: (path + "/").unicodeScalars)
    }

    /// How many keys the forgetting of a log visited (a measure, see the tests).
    private(set) var forgetVisits = 0

    private static func index(_ key: String, in below: inout [String: Set<String>]) {
        var current = key
        while let parent = parentKey(of: current) {
            current = parent
            below[current, default: []].insert(key)
        }
    }

    /// Forgets `path` and everything below it by the index; each key is visited once per forgetting that removes it
    /// (an entry that is no longer a record is just dropped from the index).
    private mutating func forget(_ path: String, below: inout [String: Set<String>]) {
        forgetVisits += 1
        moved[path] = nil
        seen[path] = nil
        for key in below.removeValue(forKey: path) ?? [] {
            forgetVisits += 1
            moved[key] = nil
            seen[key] = nil
        }
    }

    var encoded: Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return (try? encoder.encode(Stored(moved: moved, seen: seen))) ?? Data()
    }

    /// A record for the log. It starts with a newline (not ends with one): a line cut short before it cannot take
    /// this one along.
    static func logLine(for path: String, at time: Double, identity: Identity, origin: String? = nil) -> Data {
        line(LogLine(path: path, time: time, identity: identity, origin: origin))
    }

    static func forgetLine(for path: String) -> Data {
        line(LogLine(path: path, forget: true))
    }

    private static func line(_ entry: LogLine) -> Data {
        var data = Data([UInt8(ascii: "\n")])
        data.append((try? JSONEncoder().encode(entry)) ?? Data())
        return data
    }

    /// The moment of the item at `path` (a folded path): the later of the note of the nearest folder (or of the
    /// path itself) and the moment the path was first seen. `nil` when nothing is known.
    ///
    /// With `live` (the identity of everything that is in the trash now, by folded path) only the records that
    /// were made for what lies at their path now count; the others are as good as unknown.
    func time(for path: String, live: [String: Identity]? = nil) -> Double? {
        func counts(_ key: String, _ record: Record?) -> Bool {
            guard let record else { return false }
            guard let live else { return true }
            return live[key] == record.identity
        }
        var ancestor: Double?
        var current = path
        while true {
            if let record = moved[current], counts(current, record) {
                ancestor = record.time
                break
            }
            guard let parent = Self.parentKey(of: current) else { break }
            current = parent
        }
        switch (ancestor, counts(path, seen[path]) ? seen[path]?.time : nil) {
        case (let a?, let s?): return max(a, s)
        case (let a?, nil): return a
        case (nil, let s?): return s
        case (nil, nil): return nil
        }
    }

    /// An item went to the trash at `time`. A later note of the same item wins; an earlier one never replaces it.
    mutating func note(_ path: String, at time: Double, identity: Identity, origin: String? = nil) {
        let record = Record(time: time, identity: identity, origin: origin)
        moved[path] = Self.newer(moved[path], record)
        seen[path] = Self.newer(seen[path], record)
    }

    private static func newer(_ old: Record?, _ new: Record) -> Record {
        guard let old, old.identity == new.identity, old.time > new.time else { return new }
        return old
    }

    /// The item at `path` is gone: forgets it and everything below it.
    mutating func forget(_ path: String) {
        for key in moved.keys where key == path || Self.key(key, isBelow: path) { moved[key] = nil }
        for key in seen.keys where key == path || Self.key(key, isBelow: path) { seen[key] = nil }
    }

    /// The path an item had before it was trashed, from the note of the item itself or of the nearest folder above it
    /// (the rest of the path is the same inside a folder). `parts` are the components of the path in the trash
    /// without `.trash`; `live` is what lies in the trash now. `nil` when nothing is noted (an older item).
    func origin(ofTrashed parts: [String], live: [String: Identity]) -> String? {
        var count = parts.count
        while count > 0 {
            let key = VaultPath.folded((([Vault.trashFolderName]) + parts.prefix(count)).joined(separator: "/"))
            if let record = moved[key], live[key] == record.identity, let origin = record.origin {
                return ([origin] + parts.dropFirst(count)).joined(separator: "/")
            }
            if moved[key] != nil { return nil }
            count -= 1
        }
        return nil
    }

    /// Gives a listed path the moment it was first seen, unless it has a moment of its own already.
    @discardableResult
    mutating func markSeenIfNeeded(_ path: String, at time: Double, identity: Identity) -> Bool {
        guard moved[path] == nil, seen[path] == nil else { return false }
        seen[path] = Record(time: time, identity: identity)
        return true
    }

    /// Drops the records that were made for something else than what lies at their path now (`live`: the
    /// identity of every file and folder in the trash). They are then as good as unknown.
    mutating func dropRecords(notMatching live: [String: Identity]) {
        for (key, record) in moved where live[key] != nil && live[key] != record.identity { moved[key] = nil }
        for (key, record) in seen where live[key] != nil && live[key] != record.identity { seen[key] = nil }
    }

    /// Keeps what belongs to something that is still in the trash. `alive` holds every existing path and all
    /// the folders above it, so this costs one lookup per key.
    mutating func prune(keeping alive: Set<String>) {
        for key in moved.keys where !alive.contains(key) { moved[key] = nil }
        for key in seen.keys where !alive.contains(key) { seen[key] = nil }
    }

    /// `path` and the folders above it, folded.
    static func withAncestors(of paths: [String]) -> Set<String> {
        var alive = Set<String>()
        for path in paths {
            var current = path
            while alive.insert(current).inserted {
                guard let parent = parentKey(of: current) else { break }
                current = parent
            }
        }
        return alive
    }
}

extension Vault {
    static var briefLockAttempts: Int { 4 }

    var trashLedgerLockPath: String { rootURL.path + "/" + Self.metadataFolderName + "/trash.lock" }

    /// Runs `body` while holding the lock of the trash (`.note62/trash.lock`); `body` is told whether it holds it.
    /// Without the lock (it could not be taken in time) `body` still runs: a trashing must not fail because of
    /// the ledger. Whatever needs the lock for safety (deleting, writing the snapshot) must check the flag.
    ///
    /// With `briefly` the lock is tried a few times (``briefLockAttempts``, about 75 ms) and then given up, for what
    /// must not wait behind a long listing or emptying (a move to the trash).
    func withTrashLock<T>(briefly: Bool = false, _ body: (_ locked: Bool) throws -> T) throws -> T {
        var outcome: Result<T, Error>?
        do {
            if briefly {
                let held = try AtomicFile.withLockIfFree(at: trashLedgerLockPath, attempts: Self.briefLockAttempts) {
                    outcome = Result { try body(true) }
                }
                if !held { return try body(false) }
            } else {
                try AtomicFile.withLock(at: trashLedgerLockPath) { outcome = Result { try body(true) } }
            }
        } catch {
            if outcome == nil { return try body(false) }
            throw error
        }
        return try outcome!.get()
    }

    /// The ledger as it is on disk: the snapshot and the log, folded.
    func loadTrashLedger() -> TrashLedger {
        var isIncomplete = false
        func read(_ name: String) -> Data? {
            do {
                return try readFileData(components: [Self.trashFolderName, name], path: name)
            } catch VaultError.notFound {
                return nil
            } catch {
                isIncomplete = true
                return nil
            }
        }
        var ledger = TrashLedger(snapshot: read(TrashLedger.fileName), log: read(TrashLedger.logName))
        ledger.isIncomplete = isIncomplete
        return ledger
    }

    /// Writes the snapshot and drops the log that is part of it now. Call under the lock.
    func storeTrashLedger(_ ledger: TrashLedger) throws {
        guard !ledger.isForeign, !ledger.isIncomplete else { return }
        let directory = try openDirectory([Self.trashFolderName], create: false, path: Self.trashFolderName)
        defer { close(directory) }
        try AtomicFile.write(
            ledger.encoded, inDirectory: directory, name: TrashLedger.fileName, path: TrashLedger.fileName)
        // The log is dropped only if nothing was appended to it since it was read (a move that did not wait for
        // the lock appends without it); otherwise it stays and is folded in again the next time, which gives the
        // same result because the lines are replayed in the order they were written.
        var info = stat()
        let size = fstatat(directory, TrashLedger.logName, &info, AT_SYMLINK_NOFOLLOW) == 0 ? Int(info.st_size) : 0
        if size == ledger.logBytes { unlinkat(directory, TrashLedger.logName, 0) }
    }

    /// The size of the log now; changes whenever somebody notes a move or a forgetting.
    func trashLogSize() -> Int64 {
        var info = stat()
        let path = rootURL.path + "/" + Self.trashFolderName + "/" + TrashLedger.logName
        return lstat(path, &info) == 0 ? Int64(info.st_size) : 0
    }

    /// Appends to the log (`O_APPEND`, so lines of concurrent writers do not mix). Returns the size of the log.
    @discardableResult
    func appendToTrashLog(_ data: Data) -> Int64? {
        guard let directory = try? openDirectory([Self.trashFolderName], create: true, path: Self.trashFolderName)
        else { return nil }
        defer { close(directory) }
        let descriptor = openat(
            directory, TrashLedger.logName, O_WRONLY | O_CREAT | O_APPEND | O_NOFOLLOW | O_CLOEXEC, 0o644)
        guard descriptor >= 0 else { return nil }
        defer { close(descriptor) }
        guard data.withUnsafeBytes({ write(descriptor, $0.baseAddress, $0.count) }) == data.count else { return nil }
        var info = stat()
        return fstat(descriptor, &info) == 0 ? Int64(info.st_size) : nil
    }

    /// Notes that an item is about to go (or has gone) to `trashPath` at `moment`: one line appended to the log.
    /// It is written **before** the rename, so there is no moment when the item is in the trash without its note.
    /// Best effort: without a note an ordinary item is first seen later, which only delays its emptying. With the lock (`locked`) a log that grew past ``logLimit`` is folded into the snapshot. Returns
    /// whether the note was written: a journal goes only with it.
    @discardableResult
    func noteTrashed(
        _ trashPath: String, at moment: Date, identity: TrashLedger.Identity, origin: String? = nil, locked: Bool,
        limit: Int64 = Vault.logLimit
    ) -> Bool {
        let line = TrashLedger.logLine(
            for: VaultPath.folded(trashPath), at: moment.timeIntervalSince1970, identity: identity, origin: origin)
        guard let size = appendToTrashLog(line) else { return false }
        if locked, size > limit { try? storeTrashLedger(loadTrashLedger()) }
        return true
    }

    /// A log bigger than this (1 MiB, some 8 000 notes) is folded into the snapshot by the next writer under the lock.
    static var logLimit: Int64 { 1 << 20 }

    /// Notes that the items are gone (deleted or restored), so a later item at the same path does not meet their
    /// moment.
    func noteForgotten(_ trashPaths: [String]) {
        guard !trashPaths.isEmpty else { return }
        var data = Data()
        for path in trashPaths { data.append(TrashLedger.forgetLine(for: VaultPath.folded(path))) }
        appendToTrashLog(data)
    }
}

extension TrashLedger.Identity {
    init(_ info: stat) {
        let isFolder = info.st_mode & mode_t(S_IFMT) == mode_t(S_IFDIR)
        #if canImport(Darwin)
        let nanoseconds = Int64(info.st_mtimespec.tv_sec) * 1_000_000_000 + Int64(info.st_mtimespec.tv_nsec)
        #else
        let nanoseconds = Int64(info.st_mtim.tv_sec) * 1_000_000_000 + Int64(info.st_mtim.tv_nsec)
        #endif
        self.init(
            device: UInt64(truncatingIfNeeded: info.st_dev), inode: UInt64(info.st_ino),
            stamp: isFolder ? 0 : nanoseconds)
    }
}
