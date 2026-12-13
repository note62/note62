import Foundation

#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

/// When each item got into the trash (`.trash/.trash-times.json`). The change time of a file is no help: moving a
/// folder does not change the files in it, and some file systems (FAT, exFAT) have no change time at all. The
/// ledger is local state of the device (`.trash/` is never synchronized).
///
/// A key is the path of an item below the vault root (`.trash/Work`, `.trash/Notes/a.md`) and covers everything
/// below it; the longest matching key wins. Something without a key (an old trash, a file put there by hand, a
/// damaged ledger) is first seen when the trash is listed and gets that moment, so it is never emptied sooner
/// than the retention after the app first saw it.
struct TrashLedger: Equatable {
    static let fileName = ".trash-times.json"

    private struct Stored: Codable {
        var version = 1
        var items: [String: Double] = [:]
    }

    private(set) var times: [String: Double] = [:]

    init() {}

    /// A ledger that cannot be read is an empty one.
    init(data: Data?) {
        guard let data, let stored = try? JSONDecoder().decode(Stored.self, from: data), stored.version == 1 else {
            return
        }
        times = stored.items
    }

    var encoded: Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return (try? encoder.encode(Stored(items: times))) ?? Data()
    }

    /// The moment of the item that covers `path` (the item itself or its nearest folder), if there is one.
    func time(covering path: String) -> Double? {
        var current = path
        while !current.isEmpty {
            if let time = times[current] { return time }
            current = VaultPath.parent(of: current)
        }
        return nil
    }

    /// Sets the moment of an item and forgets what was known about anything below it.
    mutating func set(_ path: String, to time: Double) {
        removeSubtree(path)
        times[path] = time
    }

    mutating func setUnknown(_ path: String, to time: Double) {
        times[path] = time
    }

    mutating func removeSubtree(_ path: String) {
        for key in times.keys where key == path || VaultPath.isDescendant(key, of: path) { times[key] = nil }
    }

    /// Drops the keys of things that are not in the trash any more.
    mutating func keep(only existing: [String]) {
        for key in times.keys {
            let alive = existing.contains { $0 == key || VaultPath.isDescendant($0, of: key) }
            if !alive { times[key] = nil }
        }
    }
}

extension Vault {
    var trashLedgerLockPath: String { rootURL.path + "/" + Self.metadataFolderName + "/trash.lock" }

    func readTrashLedger() -> TrashLedger {
        let data = try? readFileData(
            components: [Self.trashFolderName, TrashLedger.fileName], path: TrashLedger.fileName)
        return TrashLedger(data: data)
    }

    func writeTrashLedger(_ ledger: TrashLedger) throws {
        let directory = try openDirectory([Self.trashFolderName], create: false, path: Self.trashFolderName)
        defer { close(directory) }
        try AtomicFile.write(
            ledger.encoded, inDirectory: directory, name: TrashLedger.fileName, path: TrashLedger.fileName)
    }

    /// Changes the ledger under its lock; the write is atomic.
    func updateTrashLedger<T>(_ change: (inout TrashLedger) -> T) throws -> T {
        try AtomicFile.withLock(at: trashLedgerLockPath) {
            var ledger = readTrashLedger()
            let before = ledger
            let result = change(&ledger)
            if ledger != before { try writeTrashLedger(ledger) }
            return result
        }
    }

    /// Notes when an item got into the trash. Best effort: without a record the item is first seen later, which
    /// only delays its emptying.
    func recordTrashed(_ trashPath: String, at moment: Date) {
        _ = try? updateTrashLedger { $0.set(trashPath, to: moment.timeIntervalSince1970) }
    }
}
