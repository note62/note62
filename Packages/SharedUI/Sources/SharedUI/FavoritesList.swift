import Foundation
import VaultKit

/// How the list of favorite notes is ordered (docs/09), kept in the settings of the left panel.
public enum FavoriteOrder: String, CaseIterable, Sendable {
    /// The order the user made by dragging.
    case custom
    /// By the name without the extension, in the natural (Finder) order.
    case name
    /// By the time of the last change, the newest first.
    case modified
}

/// The favorite notes of a vault: paths from the root of the vault (NFC) in the order the user chose, without
/// duplicates. A pure value: the session keeps it and ``FavoritesStore`` reads and writes it.
public struct FavoritesList: Equatable, Sendable {
    public private(set) var paths: [String]

    public init(paths: [String] = []) {
        self.paths = []
        for path in paths { append(path) }
    }

    public var isEmpty: Bool { paths.isEmpty }

    public func contains(_ path: String) -> Bool {
        let key = VaultPath.normalized(path)
        return paths.contains(key)
    }

    /// Adds a path at the end; a path that is there already stays where it is.
    public mutating func add(_ path: String) {
        append(path)
    }

    /// Takes a path out of the list.
    public mutating func remove(_ path: String) {
        let key = VaultPath.normalized(path)
        paths.removeAll { $0 == key }
    }

    /// Takes out everything at or below `path` (a note, or a folder that went to the trash).
    public mutating func remove(under path: String) {
        paths.removeAll { VaultPath.isDescendant($0, of: path) }
    }

    /// Puts `path` in front of `target`, or at the end when `target` is `nil`. Nothing changes when either is not
    /// in the list.
    public mutating func move(_ path: String, before target: String?) {
        let key = VaultPath.normalized(path)
        guard let from = paths.firstIndex(of: key) else { return }
        let targetKey = target.map(VaultPath.normalized)
        if let targetKey, !paths.contains(targetKey) { return }
        if targetKey == key { return }
        paths.remove(at: from)
        if let targetKey, let to = paths.firstIndex(of: targetKey) {
            paths.insert(key, at: to)
        } else {
            paths.append(key)
        }
    }

    /// Follows renames and moves of notes and folders: a path at or below a moved item gets the new place. The
    /// order stays; a path that would then be there twice stays once.
    public mutating func apply(moves: [(from: String, to: String)]) {
        guard !moves.isEmpty else { return }
        var seen = Set<String>()
        paths = paths.compactMap { path in
            let moved = VaultPath.normalized(Self.moved(path, by: moves))
            return seen.insert(moved).inserted ? moved : nil
        }
    }

    /// The path an item has after the moves.
    static func moved(_ path: String, by moves: [(from: String, to: String)]) -> String {
        for move in moves where VaultPath.isDescendant(path, of: move.from) {
            let rest = VaultPath.components(path).dropFirst(VaultPath.components(move.from).count)
            return ([move.to] + rest).joined(separator: "/")
        }
        return path
    }

    /// The paths in the given order. `modified` gives the time of the last change by path; a path without a time
    /// comes last. `title` gives the name shown for a path. Equal names or times keep the order of the list.
    public func sorted(
        by order: FavoriteOrder, modified: [String: Date] = [:], title: ((String) -> String)? = nil
    ) -> [String] {
        let title = title ?? Self.title
        switch order {
        case .custom:
            return paths
        case .name:
            return paths.enumerated().sorted { first, second in
                let result = title(first.element).localizedStandardCompare(title(second.element))
                return result == .orderedSame ? first.offset < second.offset : result == .orderedAscending
            }.map(\.element)
        case .modified:
            return paths.enumerated().sorted { first, second in
                let one = modified[first.element], two = modified[second.element]
                switch (one, two) {
                case (let one?, let two?): return one == two ? first.offset < second.offset : one > two
                case (_?, nil): return true
                case (nil, _?): return false
                case (nil, nil): return first.offset < second.offset
                }
            }.map(\.element)
        }
    }

    /// The name of the note without the extension.
    static func title(_ path: String) -> String {
        (VaultPath.name(of: path) as NSString).deletingPathExtension
    }

    private mutating func append(_ path: String) {
        let key = VaultPath.normalized(path)
        guard !key.isEmpty, !paths.contains(key) else { return }
        paths.append(key)
    }
}

/// A rename or a move of an item, as the list follows it.
public struct FavoriteMove: Equatable, Sendable {
    public var from: String
    public var to: String

    public init(from: String, to: String) {
        self.from = from
        self.to = to
    }
}

/// One change of the list. The session keeps the changes that are not written yet, and the store applies them to
/// the file as it is at that moment, so that two windows changing the list do not overwrite each other.
public enum FavoritesChange: Equatable, Sendable {
    case add(String)
    case remove(String)
    case removeUnder(String)
    case move(String, before: String?)
    case follow([FavoriteMove])
}

extension FavoritesList {
    public mutating func apply(_ change: FavoritesChange) {
        switch change {
        case .add(let path): add(path)
        case .remove(let path): remove(path)
        case .removeUnder(let path): remove(under: path)
        case .move(let path, let target): move(path, before: target)
        case .follow(let moves): apply(moves: moves.map { (from: $0.from, to: $0.to) })
        }
    }
}

/// What reading `.note62/favorites.json` found.
public enum FavoritesFileState: Equatable, Sendable {
    /// There is no file: no favorites yet.
    case missing
    case list(FavoritesList)
    /// The file is not valid JSON of the format, or it is of a newer version: it is never replaced without asking.
    case invalid(String)
}

/// The file `.note62/favorites.json` of a vault (docs/01): the version of the format and the paths of the favorite
/// notes from the root of the vault (NFC) in the user's order. Like the saved views it is written atomically (a
/// temporary file, then a rename). A file that cannot be read, or has another version, is left alone.
public struct FavoritesStore: Sendable {
    public static let fileName = "favorites.json"
    public static let formatVersion = 1

    public let vault: Vault

    public init(vault: Vault) {
        self.vault = vault
    }

    private struct File: Codable {
        var version: Int
        var paths: [String]
    }

    private var folderURL: URL {
        vault.rootURL.appendingPathComponent(Vault.metadataFolderName, isDirectory: true)
    }

    private var fileURL: URL { folderURL.appendingPathComponent(Self.fileName) }

    public func read() -> FavoritesFileState {
        var info = stat()
        if lstat(fileURL.path, &info) != 0 {
            return errno == ENOENT ? .missing : .invalid("The file cannot be read.")
        }
        // A link could lead out of the vault.
        guard (info.st_mode & S_IFMT) == S_IFREG else { return .invalid("The file is not a regular file.") }
        guard let data = try? Data(contentsOf: fileURL) else { return .invalid("The file cannot be read.") }
        guard let file = try? JSONDecoder().decode(File.self, from: data) else {
            return .invalid("The file is not in the format of favorites.")
        }
        guard file.version == Self.formatVersion else {
            return .invalid("The file has the version \(file.version) of the format.")
        }
        return .list(FavoritesList(paths: file.paths))
    }

    /// Serializes the changes of the file in this process (every window of a vault has its own session) and
    /// numbers them: the revision of a vault grows with every write, under the same lock as the write.
    private static let coordination = NSLock()
    nonisolated(unsafe) private static var revisions: [String: Int] = [:]

    private var revisionKey: String { vault.rootURL.standardizedFileURL.path }

    /// The file as it is now with its revision (the number of the last write of this vault in this process).
    public func snapshot() -> (state: FavoritesFileState, revision: Int) {
        Self.coordination.lock()
        defer { Self.coordination.unlock() }
        return (read(), Self.revisions[revisionKey, default: 0])
    }

    /// Reads the file as it is now, applies the changes and writes the result (only when something changed), all
    /// under one lock: changes of two windows made at the same time are both kept. Returns the new list with its
    /// revision; a result with a lower revision is older than one with a higher, whatever order they arrive in.
    /// Refuses when the file is not one this version understands.
    public func update(applying changes: [FavoritesChange]) throws -> (list: FavoritesList, revision: Int) {
        Self.coordination.lock()
        defer { Self.coordination.unlock() }
        var list = FavoritesList()
        switch read() {
        case .missing: break
        case .list(let current): list = current
        case .invalid(let reason): throw FavoritesError.unreadable(reason)
        }
        let before = list
        for change in changes { list.apply(change) }
        if list != before {
            try write(list)
            Self.revisions[revisionKey, default: 0] += 1
        }
        return (list, Self.revisions[revisionKey, default: 0])
    }

    /// Writes the list. Refuses when the file that is there is not one this version understands.
    public func write(_ list: FavoritesList) throws {
        if case .invalid(let reason) = read() { throw FavoritesError.unreadable(reason) }
        try FileManager.default.createDirectory(at: folderURL, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        var data = try encoder.encode(File(version: Self.formatVersion, paths: list.paths))
        data.append(0x0A)
        try data.write(to: fileURL, options: .atomic)
    }
}

public enum FavoritesError: Error, Equatable, Sendable {
    /// The file of favorites is there but not valid; it is not replaced.
    case unreadable(String)
}
