import Foundation
import VaultKit

/// The local backup of files that were removed for good because a lock record of another device said so
/// (`.note62/lock-erased/<time>-<name>.n62lock`). Not a synchronized path, not in the vault tree, not indexed.
enum ErasedCopyNames {
    static let folder = ".note62/lock-erased"

    static func stamp(_ date: Date) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .gmt
        let parts = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        return String(
            format: "%04d%02d%02dT%02d%02d%02dZ", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0, parts.hour ?? 0,
            parts.minute ?? 0, parts.second ?? 0)
    }

    /// The longest file name (in UTF-8 bytes) the file systems of the apps take.
    static let maxNameBytes = 255

    /// `<time>-<name>.n62lock` where `name` is the last path component (a protected note or attachment keeps its
    /// own `.n62lock` suffix only once). A long `name` is cut at a whole character so that the backup name, with the
    /// time, the counter and the suffix, stays within ``maxNameBytes``.
    static func fileName(for path: String, at date: Date, counter: Int = 0) -> String {
        let suffix = counter == 0 ? "" : "-\(counter)"
        let prefix = "\(stamp(date))-"
        let budget = maxNameBytes - prefix.utf8.count - suffix.utf8.count - ".n62lock".utf8.count
        var name = ""
        var bytes = 0
        for character in VaultPath.name(of: path) {
            bytes += character.utf8.count
            guard bytes <= budget else { break }
            name.append(character)
        }
        return "\(prefix)\(name)\(suffix).n62lock"
    }

    /// The time in a file name, `nil` for a name that is not a backup of this kind.
    static func date(of name: String) -> Date? {
        let digits = name.prefix(16)
        guard digits.count == 16, name.dropFirst(16).hasPrefix("-"), name.hasSuffix(".n62lock") else { return nil }
        let parts = Array(digits)
        guard parts[8] == "T", parts[15] == "Z" else { return nil }
        let numbers = (digits.prefix(8) + digits.dropFirst(9).prefix(6)).compactMap(\.wholeNumberValue)
        guard numbers.count == 14 else { return nil }
        func value(_ range: Range<Int>) -> Int { numbers[range].reduce(0) { $0 * 10 + $1 } }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .gmt
        return calendar.date(
            from: DateComponents(
                year: value(0..<4), month: value(4..<6), day: value(6..<8), hour: value(8..<10),
                minute: value(10..<12), second: value(12..<14)))
    }
}

/// The lock journal of a vault (`docs/16-zamcene-poznamky.md`) lives in `.note62/lock-journal/`, which the vault
/// hides from its own API.
enum LockJournalPaths {
    static let folder = ".note62/lock-journal/"

    /// `.note62/lock-journal/<name>.json` and `.note62/lock-journal/acks/<name>.json`, plain names only.
    static func isJournalFile(_ path: String) -> Bool {
        guard path.hasPrefix(folder) else { return false }
        var rest = Substring(path.dropFirst(folder.count))
        if rest.hasPrefix("acks/") { rest = rest.dropFirst(5) }
        return isPlainJSONName(rest)
    }

    static func isAck(_ path: String) -> Bool { path.hasPrefix(folder + "acks/") }

    /// `<name>.json` with ASCII letters, digits, `-`, `_` and `.`, not starting with a dot.
    static func isPlainJSONName(_ name: Substring) -> Bool {
        name.hasSuffix(".json") && name.count > 5 && !name.hasPrefix(".")
            && name.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "-_.".contains($0)) }
    }
}

/// The files of `.note62/` that a store may hand to the engine, and only when lock support is switched on: the
/// journal and the lock state (`locked.json`, `lock-keys/<name>.json`, `locked-folders/<name>.json`, docs/16).
/// Nothing else of `.note62/` is ever synchronized.
enum LockStatePaths {
    static let index = ".note62/locked.json"
    static let keysFolder = ".note62/lock-keys/"
    static let foldersFolder = ".note62/locked-folders/"

    /// The folders that hold synchronized files (with a trailing slash).
    static let folders = [LockJournalPaths.folder, LockJournalPaths.folder + "acks/", keysFolder, foldersFolder]

    /// A file of the lock state that is not a journal file: the first step of a synchronization (the keys must be
    /// here before a transition is applied).
    static func isStateFile(_ path: String) -> Bool {
        path == index || isKeyFile(path) || isFolderMarker(path)
    }

    /// `.note62/lock-keys/<name>.json`: a pair of keys. Never deleted by a synchronization, retired pairs stay.
    static func isKeyFile(_ path: String) -> Bool { isFile(path, in: keysFolder) }

    static func isFolderMarker(_ path: String) -> Bool { isFile(path, in: foldersFolder) }

    /// Everything the engine synchronizes of `.note62/`.
    static func isSynced(_ path: String) -> Bool { LockJournalPaths.isJournalFile(path) || isStateFile(path) }

    private static func isFile(_ path: String, in folder: String) -> Bool {
        path.hasPrefix(folder) && LockJournalPaths.isPlainJSONName(path.dropFirst(folder.count))
    }
}
