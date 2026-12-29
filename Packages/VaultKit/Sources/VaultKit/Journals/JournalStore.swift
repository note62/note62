import Foundation

#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif

/// The settings of one journal (ADR 0015): a folder of the vault marked as a journal. Whether it is protected is not
/// here: a journal is protected when its folder is (docs/16).
public struct JournalSettings: Sendable, Equatable {
    /// The choices of `lockAfter`, in seconds.
    public static let lockChoices = [0, 60, 300]

    /// The folder, without leading or trailing slash.
    public var path: String
    /// How long after it was left a protected journal closes.
    public var lockAfter: Int
    public var suggestions: Bool
    public var recordPlace: Bool
    /// Whether agents may read an unprotected journal.
    public var agents: Bool

    public init(
        path: String, lockAfter: Int = 60, suggestions: Bool = true, recordPlace: Bool = false, agents: Bool = false
    ) {
        self.path = VaultPath.components(path).joined(separator: "/")
        self.lockAfter = lockAfter
        self.suggestions = suggestions
        self.recordPlace = recordPlace
        self.agents = agents
    }
}

/// What `.note62/journals/` says.
public struct JournalMarks: Sendable, Equatable {
    /// The journals, by path.
    public var journals: [JournalSettings]
    /// A mark cannot be read or understood. Which folder it closes to agents is unknown, so they get none (ADR 0015).
    public var isDamaged: Bool

    public init(journals: [JournalSettings], isDamaged: Bool) {
        self.journals = journals
        self.isDamaged = isDamaged
    }
}

/// Why a folder with journals was not moved. Nothing has changed.
public enum JournalMoveError: Error, Equatable {
    /// The marks cannot be read, or not written under the new path.
    case marksNotMovable
    /// The new place lies in another journal; journals cannot be nested.
    case nested
}

/// The marks of the journals: one file `.note62/journals/<id>.json` per journal, where the id is derived from the
/// path like that of a locked folder, so two devices that mark folders offline never write the same file.
public struct JournalStore: Sendable {
    private static let maximumSize = 64_000
    private static let version = 1

    let vault: Vault
    /// The folder of the marks: the one of the vault, or that of the trash (`TrashedJournals.swift`).
    let components: [String]

    public init(vault: Vault) {
        self.init(vault: vault, components: [Vault.metadataFolderName, "journals"])
    }

    init(vault: Vault, components: [String]) {
        self.vault = vault
        self.components = components
    }

    /// The file name stem of a journal: the first 16 bytes of SHA-256 over the path, as hex.
    public static func identifier(for path: String) -> String {
        let normalized = VaultPath.components(path).joined(separator: "/")
        return SHA256.hash(data: Data(normalized.utf8)).prefix(16).map { String(format: "%02x", $0) }.joined()
    }

    // MARK: - Reading

    public func marks() -> JournalMarks {
        let folder = vault.rootURL.appendingPathComponent(components.joined(separator: "/"))
        let names: [String]
        do {
            names = try FileManager.default.contentsOfDirectory(atPath: folder.path)
        } catch {
            // Only a confirmed absence: a folder that cannot be reached also looks as if it did not exist.
            var status = stat()
            let isMissing = lstat(folder.path, &status) != 0 && errno == ENOENT
            return JournalMarks(journals: [], isDamaged: !isMissing)
        }
        var journals: [JournalSettings] = []
        var isDamaged = false
        for name in names {
            // A file of iCloud that is not downloaded stands as a hidden placeholder.
            if name.hasPrefix(".") {
                if name.hasSuffix(".json.icloud") { isDamaged = true }
                continue
            }
            guard name.hasSuffix(".json") else { continue }
            let stored = (try? read(name)).flatMap(Self.settings)
            if let stored, name == Self.identifier(for: stored.path) + ".json" {
                journals.append(stored)
            } else {
                isDamaged = true
            }
        }
        return JournalMarks(journals: journals.sorted { $0.path < $1.path }, isDamaged: isDamaged)
    }

    /// The journal of the folder `path`.
    public func settings(of path: String) -> JournalSettings? {
        let wanted = Self.comparable(path)
        return marks().journals.first { Self.comparable($0.path) == wanted }
    }

    /// The journal `path` lies in, or is.
    public func settings(containing path: String) -> JournalSettings? {
        let path = Self.comparable(path)
        return marks().journals.first { Self.isWithin(path, Self.comparable($0.path)) }
    }

    // MARK: - Writing

    /// Marks the folder as a journal. Journals cannot be nested and cannot be the root, the trash, the metadata
    /// folder or one of `folders` (the archive, the templates, the daily notes).
    ///
    /// - Throws: ``VaultError/invalidPath(_:)`` for a folder that cannot be a journal.
    public func create(_ settings: JournalSettings, forbidding folders: [String]) throws {
        let path = Self.comparable(settings.path)
        let reserved = [Vault.trashFolderName, Vault.metadataFolderName].map(Self.comparable)
        guard !path.isEmpty, !reserved.contains(where: { Self.isWithin(path, $0) }),
            !folders.map(Self.comparable).contains(path),
            !marks().journals.map({ Self.comparable($0.path) })
                .contains(where: { Self.isWithin(path, $0) || Self.isWithin($0, path) })
        else { throw VaultError.invalidPath(settings.path) }
        try save(settings)
    }

    /// Writes the settings of a journal; keys of the file this version does not know stay.
    public func save(_ settings: JournalSettings) throws {
        guard !settings.path.isEmpty, JournalSettings.lockChoices.contains(settings.lockAfter) else {
            throw VaultError.invalidPath(settings.path)
        }
        try write(settings, over: object(of: settings.path))
    }

    /// Removes the mark of the folder and of every folder below it; what of them is in the trash keeps it there.
    public func remove(_ path: String) throws {
        let path = Self.comparable(path)
        for journal in marks().journals where Self.isWithin(Self.comparable(journal.path), path) {
            try retire(journal.path)
        }
    }

    /// The journals of the folder at `path` and below it, as their marks spell them.
    func journals(atOrBelow path: String) -> [String] {
        let folder = VaultPath.components(path)
        let wanted = Self.comparable(path)
        return marks().journals.map(\.path).filter {
            Self.isWithin(Self.comparable($0), wanted)
                && !isAnotherFolder(VaultPath.components($0).prefix(folder.count), than: folder)
        }
    }

    /// Takes the marks of the folder and of the folders below it along with a rename or a move.
    public func move(from source: String, to destination: String) throws {
        let old = VaultPath.components(source)
        let new = VaultPath.components(destination)
        let comparableSource = Self.comparable(source)
        for journal in marks().journals where Self.isWithin(Self.comparable(journal.path), comparableSource) {
            var moved = journal
            moved.path = (new + VaultPath.components(journal.path).dropFirst(old.count)).joined(separator: "/")
            guard moved.path != journal.path else { continue }
            // The new mark first: an interruption leaves one too many, never none.
            try write(moved, over: object(of: journal.path))
            try retire(journal.path)
        }
    }

    /// Whether `components`, which differ from `folder` at most in case, name another folder: only a case-sensitive
    /// volume has both. A name that is not there means `folder`.
    private func isAnotherFolder(_ components: ArraySlice<String>, than folder: [String]) -> Bool {
        guard !components.elementsEqual(folder) else { return false }
        var (first, second) = (stat(), stat())
        let path = { (parts: [String]) in vault.rootURL.appendingPathComponent(parts.joined(separator: "/")).path }
        guard lstat(path(Array(components)), &first) == 0, lstat(path(folder), &second) == 0 else { return false }
        return first.st_ino != second.st_ino || first.st_dev != second.st_dev
    }

    /// Whether nothing is at `path`, so a mark of it has lost its folder.
    func isGone(_ path: String) -> Bool {
        var status = stat()
        guard lstat(vault.rootURL.appendingPathComponent(path).path, &status) != 0 else { return false }
        return errno == ENOENT || errno == ENOTDIR
    }

    private struct MovedMark {
        /// The mark to remove after the move; nil for one that only made room.
        let from: String?
        let path: String
        /// What the file of the path held.
        let before: [String: Any]
    }

    /// Runs `body`, which moves the folder `source` to `destination`, and takes the marks of the journals in it along
    /// (the folder itself or any below it). The new marks are written first, so a mark that cannot be written stops the
    /// move before it begins, and an interruption leaves one too many, never none. When `body` fails and the folder is
    /// still in its place, the marks are as before.
    ///
    /// - Throws: ``JournalMoveError`` when `body` was not run, or what `body` throws.
    public func moving<T>(from source: String, to destination: String, _ body: () throws -> T) throws -> T {
        let marks = marks()
        guard !marks.isDamaged else { throw JournalMoveError.marksNotMovable }
        let old = VaultPath.components(source)
        let new = VaultPath.components(destination)
        let isMoved = { (journal: JournalSettings) in
            Self.isWithin(Self.comparable(journal.path), Self.comparable(source))
                && !isAnotherFolder(VaultPath.components(journal.path).prefix(old.count), than: old)
        }
        let journals = marks.journals.filter(isMoved).map { journal in
            let below = VaultPath.components(journal.path).dropFirst(old.count)
            return (from: journal, path: (new + below).joined(separator: "/"))
        }
        guard !journals.isEmpty else { return try body() }
        // A mark of the very same path, in any case, has lost its folder and is replaced; any other that stays, also one
        // without its folder, must not meet the moved journals.
        let paths = Set(journals.map { Self.comparable($0.path) })
        let staying = Set(marks.journals.filter { !isMoved($0) }.map { Self.comparable($0.path) }).subtracting(paths)
        let isNested = paths.contains { path in
            staying.contains { Self.isWithin(path, $0) || Self.isWithin($0, path) }
        }
        guard !isNested else { throw JournalMoveError.nested }
        // In another case it has a file of its own, which would be read in place of the moved one.
        let newPaths = Set(journals.map(\.path))
        let left = marks.journals.filter { !isMoved($0) }.map(\.path).filter {
            paths.contains(Self.comparable($0)) && !newPaths.contains($0) && isGone($0)
        }

        var written: [MovedMark] = []
        func takeBack() {
            // Two marks may have been written to one path: the state before the first of them is the right one.
            for mark in written.reversed() {
                putBack(mark.before, of: mark.path)
            }
        }
        do {
            for journal in journals where journal.path != journal.from.path {
                var moved = journal.from
                moved.path = journal.path
                let before = object(of: moved.path)
                try write(moved, over: object(of: journal.from.path))
                written.append(MovedMark(from: journal.from.path, path: moved.path, before: before))
            }
            for path in left {
                let before = object(of: path)
                try delete(path)
                written.append(MovedMark(from: nil, path: path, before: before))
            }
        } catch {
            takeBack()
            throw JournalMoveError.marksNotMovable
        }
        let result: T
        do {
            result = try body()
        } catch {
            // A move that failed half way may have moved the folder already: then both marks stay.
            var status = stat()
            if lstat(vault.rootURL.appendingPathComponent(source).path, &status) == 0 { takeBack() }
            throw error
        }
        // The folder is moved: an old mark that stays names a folder that is not there.
        for from in written.compactMap(\.from) { try? retire(from) }
        return result
    }

    // MARK: - Merging

    /// Two changes of one mark on two devices, merged into the more careful one: the switches are on only when both
    /// say so, the shorter time holds. Nil when either cannot be understood.
    public static func merged(_ first: Data, _ second: Data) -> Data? {
        guard let a = settings(first), let b = settings(second),
            let objectA = try? JSONSerialization.jsonObject(with: first) as? [String: Any],
            let objectB = try? JSONSerialization.jsonObject(with: second) as? [String: Any]
        else { return nil }
        // The order of the two devices must not matter for the keys this version does not know either.
        let isOrdered = first.lexicographicallyPrecedes(second)
        var object = objectA.merging(objectB) { x, y in isOrdered ? x : y }
        object["path"] = min(a.path, b.path)
        object["lockAfter"] = min(a.lockAfter, b.lockAfter)
        object["suggestions"] = a.suggestions && b.suggestions
        object["recordPlace"] = a.recordPlace && b.recordPlace
        object["agents"] = a.agents && b.agents
        return try? encode(object)
    }

    // MARK: - Files

    static func comparable(_ path: String) -> String {
        VaultPath.components(path).map(VaultPath.folded).joined(separator: "/")
    }

    static func isWithin(_ path: String, _ folder: String) -> Bool {
        // By Unicode scalars, like VaultKit splits paths.
        path.unicodeScalars.elementsEqual(folder.unicodeScalars)
            || path.unicodeScalars.starts(with: (folder + "/").unicodeScalars)
    }

    private static func settings(_ data: Data) -> JournalSettings? {
        struct Stored: Decodable {
            var version: Int
            var path: String
            var lockAfter: Int?
            var suggestions: Bool?
            var recordPlace: Bool?
            var agents: Bool?
        }
        guard let stored = try? JSONDecoder().decode(Stored.self, from: data), stored.version == version else {
            return nil
        }
        let defaults = JournalSettings(path: stored.path)
        let settings = JournalSettings(
            path: stored.path, lockAfter: stored.lockAfter ?? defaults.lockAfter,
            suggestions: stored.suggestions ?? defaults.suggestions,
            recordPlace: stored.recordPlace ?? defaults.recordPlace, agents: stored.agents ?? defaults.agents)
        guard !settings.path.isEmpty, JournalSettings.lockChoices.contains(settings.lockAfter) else { return nil }
        return settings
    }

    static func encode(_ object: [String: Any]) throws -> Data {
        try JSONSerialization.data(
            withJSONObject: object, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
            + Data("\n".utf8)
    }

    private func read(_ name: String) throws -> Data {
        let file = components + [name]
        return try vault.readFileData(
            components: file, path: file.joined(separator: "/"), maxBytes: Self.maximumSize)
    }

    func object(of path: String) -> [String: Any] {
        let data = try? read(Self.identifier(for: path) + ".json")
        return data.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
    }

    private func write(_ settings: JournalSettings, over existing: [String: Any]) throws {
        var object = existing
        object["version"] = Self.version
        object["path"] = settings.path
        object["lockAfter"] = settings.lockAfter
        object["suggestions"] = settings.suggestions
        object["recordPlace"] = settings.recordPlace
        object["agents"] = settings.agents
        try write(object, for: settings.path)
    }

    func write(_ object: [String: Any], for journal: String) throws {
        let name = Self.identifier(for: journal) + ".json"
        let path = (components + [name]).joined(separator: "/")
        let directory = try vault.openDirectory(components, create: true, path: path)
        defer { close(directory) }
        try AtomicFile.write(try Self.encode(object), inDirectory: directory, name: name, path: path)
    }

    /// Removes the mark of a journal that is not at its path any more.
    private func retire(_ journal: String) throws {
        try keepForTrash(journal)
        try delete(journal)
    }

    /// Makes the mark what it was before a change that failed.
    func putBack(_ mark: [String: Any], of journal: String) {
        if mark.isEmpty { try? delete(journal) } else { try? write(mark, for: journal) }
    }

    func delete(_ journal: String) throws {
        let name = Self.identifier(for: journal) + ".json"
        let path = (components + [name]).joined(separator: "/")
        let directory = try vault.openDirectory(components, create: false, path: path)
        defer { close(directory) }
        guard unlinkat(directory, name, 0) == 0 || errno == ENOENT else {
            throw VaultError.io(path: path, message: String(cString: strerror(errno)))
        }
    }
}
