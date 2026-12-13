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
/// normalization do not matter.
struct TrashLedger: Equatable {
    static let fileName = ".trash-times.json"
    static let logName = ".trash-times.log"
    static let formatVersion = 1

    /// Names in the root of the trash that are never an item: they are not listed, restored or deleted, and
    /// ``Vault/moveToTrash(_:at:)`` never gives them to a trashed file.
    static func isReserved(_ name: String) -> Bool {
        let folded = VaultPath.folded(name)
        return folded == fileName || folded == logName
    }

    private struct Header: Codable {
        var version: Int
    }

    private struct Stored: Codable {
        var version = TrashLedger.formatVersion
        var moved: [String: Double] = [:]
        var seen: [String: Double] = [:]
    }

    private struct LogLine: Codable {
        var path: String
        var time: Double

        private enum CodingKeys: String, CodingKey {
            case path = "p"
            case time = "t"
        }
    }

    private(set) var moved: [String: Double] = [:]
    private(set) var seen: [String: Double] = [:]
    /// The snapshot was written by a newer version: it is read as unknown and never written over.
    private(set) var isForeign = false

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
        let decoder = JSONDecoder()
        for line in log.split(separator: UInt8(ascii: "\n")) {
            if let entry = try? decoder.decode(LogLine.self, from: Data(line)) { note(entry.path, at: entry.time) }
        }
    }

    var encoded: Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return (try? encoder.encode(Stored(moved: moved, seen: seen))) ?? Data()
    }

    static func logLine(for path: String, at time: Double) -> Data {
        var data = (try? JSONEncoder().encode(LogLine(path: path, time: time))) ?? Data()
        data.append(UInt8(ascii: "\n"))
        return data
    }

    /// The moment of the item at `path` (a folded path): the later of the note of the nearest folder (or of the
    /// path itself) and the moment the path was first seen. `nil` when nothing is known.
    func time(for path: String) -> Double? {
        var ancestor: Double?
        var current = path
        while true {
            if let time = moved[current] {
                ancestor = time
                break
            }
            guard let slash = current.lastIndex(of: "/") else { break }
            current = String(current[..<slash])
        }
        switch (ancestor, seen[path]) {
        case (let a?, let s?): return max(a, s)
        case (let a?, nil): return a
        case (nil, let s?): return s
        case (nil, nil): return nil
        }
    }

    /// An item went to the trash at `time`. A later note wins; an earlier one never replaces a later one.
    mutating func note(_ path: String, at time: Double) {
        moved[path] = max(moved[path] ?? time, time)
        seen[path] = max(seen[path] ?? time, time)
    }

    /// Gives a listed path the moment it was first seen, unless it has a moment of its own already.
    @discardableResult
    mutating func markSeenIfNeeded(_ path: String, at time: Double) -> Bool {
        guard moved[path] == nil, seen[path] == nil else { return false }
        seen[path] = time
        return true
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
                guard let slash = current.lastIndex(of: "/") else { break }
                current = String(current[..<slash])
            }
        }
        return alive
    }
}

extension Vault {
    var trashLedgerLockPath: String { rootURL.path + "/" + Self.metadataFolderName + "/trash.lock" }

    /// Runs `body` while holding the lock of the trash (`.note62/trash.lock`); `body` is told whether it holds it.
    /// Without the lock (it could not be taken in time) `body` still runs: a trashing must not fail because of
    /// the ledger. Whatever needs the lock for safety (deleting, writing the snapshot) must check the flag.
    func withTrashLock<T>(_ body: (_ locked: Bool) throws -> T) throws -> T {
        var outcome: Result<T, Error>?
        do {
            try AtomicFile.withLock(at: trashLedgerLockPath) { outcome = Result { try body(true) } }
        } catch {
            if outcome == nil { return try body(false) }
            throw error
        }
        return try outcome!.get()
    }

    /// The ledger as it is on disk: the snapshot and the log, folded.
    func loadTrashLedger() -> TrashLedger {
        func read(_ name: String) -> Data? {
            try? readFileData(components: [Self.trashFolderName, name], path: name)
        }
        return TrashLedger(snapshot: read(TrashLedger.fileName), log: read(TrashLedger.logName))
    }

    /// Writes the snapshot and drops the log that is part of it now. Call under the lock.
    func storeTrashLedger(_ ledger: TrashLedger) throws {
        guard !ledger.isForeign else { return }
        let directory = try openDirectory([Self.trashFolderName], create: false, path: Self.trashFolderName)
        defer { close(directory) }
        try AtomicFile.write(
            ledger.encoded, inDirectory: directory, name: TrashLedger.fileName, path: TrashLedger.fileName)
        unlinkat(directory, TrashLedger.logName, 0)
    }

    /// Notes that an item is about to go (or has gone) to `trashPath` at `moment`: one line appended to the log.
    /// It is written **before** the rename, so there is no moment when the item is in the trash without its note.
    /// Best effort and never an error of the move: without a note the item is first seen later, which only delays
    /// its emptying.
    func noteTrashed(_ trashPath: String, at moment: Date) {
        guard let directory = try? openDirectory([Self.trashFolderName], create: true, path: Self.trashFolderName)
        else { return }
        defer { close(directory) }
        let descriptor = openat(
            directory, TrashLedger.logName, O_WRONLY | O_CREAT | O_APPEND | O_NOFOLLOW | O_CLOEXEC, 0o644)
        guard descriptor >= 0 else { return }
        defer { close(descriptor) }
        let line = TrashLedger.logLine(for: VaultPath.folded(trashPath), at: moment.timeIntervalSince1970)
        _ = line.withUnsafeBytes { write(descriptor, $0.baseAddress, $0.count) }
    }
}
