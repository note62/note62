import Foundation

#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

/// What this device remembers about the folders excluded from agents, so that a folder renamed or moved outside the app
/// stays excluded (docs/08, "Soukromí"). The exclusion lists hold paths; this holds which folder a path meant (device,
/// inode and creation date) and the names of the files in it, for a folder that arrives again as a new one. It is kept
/// in Application Support: never in the vault and never logged.
public final class ExcludedFolderMemory: @unchecked Sendable {
    struct Mark: Codable, Equatable {
        var device: UInt64
        var inode: UInt64
        var created: Double
    }

    struct Entry: Codable, Equatable {
        /// The folder as the lists name it.
        var path: String
        var mark: Mark
        /// The files in it, relative to it.
        var names: [String] = []
        /// When the names were last read: a folder that arrives again was created later.
        var seen: Double
        /// Where the folder is now, until the lists say so too.
        var found: String?
        /// `found` was recognized by the names of the files only, which is a guess.
        var guessed = false
        /// Searched and not there: not searched again until folders of the vault change.
        var lost = false
    }

    /// A listed folder that is elsewhere now.
    public struct Move: Sendable, Equatable {
        public var from: String
        public var to: String
        /// Recognized by the names of the files only: the old path stays on the lists too.
        public var guessed: Bool

        public init(from: String, to: String, guessed: Bool) {
            (self.from, self.to, self.guessed) = (from, to, guessed)
        }
    }

    private static let registryLock = NSLock()
    nonisolated(unsafe) private static var registry: [String: ExcludedFolderMemory] = [:]

    private let vault: Vault
    private var root: URL { vault.rootURL }
    private let file: URL
    private let lock = NSLock()
    private var entries: [Entry]
    /// Tests change the disk here: after the folders were listed, before the lists are taken over.
    var didList: (@Sendable () -> Void)?

    private init(vault: Vault, file: URL) {
        self.vault = vault
        self.file = file
        entries = (try? JSONDecoder().decode([Entry].self, from: Data(contentsOf: file))) ?? []
    }

    /// The memory of `vault`, kept in `file`. From now on ``covers(_:root:listed:)`` asks it.
    public static func attach(vault: Vault, file: URL) -> ExcludedFolderMemory {
        registryLock.withLock {
            let key = vault.rootURL.path
            if let memory = registry[key], memory.file == file { return memory }
            let memory = ExcludedFolderMemory(vault: vault, file: file)
            registry[key] = memory
            return memory
        }
    }

    /// Whether `path` lies in a folder that one of the `listed` paths meant, wherever it is now. A folder that is not
    /// where it was is searched for before the answer.
    public static func covers(_ path: String, root: URL, listed: [String]) -> Bool {
        guard !listed.isEmpty, let memory = registryLock.withLock({ registry[root.path] }) else { return false }
        return memory.covers(path, listed: listed)
    }

    private func covers(_ path: String, listed: [String]) -> Bool {
        lock.withLock {
            let wanted = Set(listed.map(Self.key))
            locate(wanted, searchLost: false)
            let meant = entries.filter { wanted.contains(Self.key($0.path)) }
            guard !meant.isEmpty else { return false }
            var parts: [String] = []
            for part in VaultPath.components(path) {
                parts.append(part)
                let prefix = parts.joined(separator: "/")
                let mark = mark(prefix)
                let held = meant.contains { entry in
                    mark == entry.mark || entry.found.map(Self.key) == Self.key(prefix)
                }
                if held { return true }
            }
            return false
        }
    }

    /// Brings the memory in line with the disk and the lists, and returns the folders that are elsewhere now. Folders
    /// that left the lists are forgotten. `changed`: paths that changed (`nil`: everything may have). Reads the
    /// excluded folders: not to be called on the main thread.
    public func reconcile(listed: [String], changed: [String]?, foldersChanged: Bool) -> [Move] {
        let wanted = Set(listed.map(Self.key))
        // Every folder a listed path stands for: a volume that tells case apart may have more than one.
        let spelled = listed.flatMap(spellings)
        let (before, stale): ([Entry], [String]) = lock.withLock {
            let before = entries
            entries.removeAll { !wanted.contains(Self.key($0.path)) }
            for folder in spelled {
                guard let mark = mark(folder), !entries.contains(where: { $0.mark == mark || $0.path == folder })
                else { continue }
                entries.append(Entry(path: folder, mark: mark, seen: Date().timeIntervalSince1970))
            }
            locate(wanted, searchLost: foldersChanged)
            let stale = entries.filter { entry in
                entry.found == nil && mark(entry.path) != nil
                    && (entry.names.isEmpty || (changed?.contains { Self.related($0, entry.path) } ?? true))
            }
            return (before, stale.map(\.path))
        }
        // Listed outside the lock: the checks of the agents do not wait for it.
        let read = stale.map { path in (path, contents(of: path).filter { !$0.isFolder }.map(\.path)) }
        didList?()
        return lock.withLock {
            for (path, names) in read {
                // Another folder under the name than the remembered one: it is taken over only when the remembered
                // one was searched for and is not there, or it would be lost for good.
                guard let index = entries.firstIndex(where: { $0.path == path }), let mark = mark(path),
                    mark == entries[index].mark || entries[index].lost
                else { continue }
                // Replaced in place (a checkout writes the folder anew): the path still means it.
                entries[index].mark = mark
                entries[index].lost = false
                entries[index].names = names
                entries[index].seen = Date().timeIntervalSince1970
            }
            if entries != before { save() }
            return entries.compactMap { entry in
                entry.found.map { Move(from: entry.path, to: $0, guessed: entry.guessed) }
            }
        }
    }

    /// Forgets the folders that left the lists and remembers the identity of listed ones that are not remembered yet. Cheap: the names are read by
    /// ``reconcile(listed:changed:foldersChanged:)``.
    public func remember(_ listed: [String]) {
        lock.withLock {
            let before = entries
            let wanted = Set(listed.map(Self.key))
            entries.removeAll { !wanted.contains(Self.key($0.path)) }
            for folder in listed.flatMap(spellings) {
                guard let mark = mark(folder), !entries.contains(where: { $0.mark == mark || $0.path == folder })
                else { continue }
                entries.append(Entry(path: folder, mark: mark, seen: Date().timeIntervalSince1970))
            }
            if entries != before { save() }
        }
    }

    /// The paths on the disk that `folder` stands for, compared without regard to case or Unicode form.
    private func spellings(_ folder: String) -> [String] {
        var found = [""]
        for part in VaultPath.components(folder) {
            found = found.flatMap { parent -> [String] in
                let base = parent.isEmpty ? root : root.appendingPathComponent(parent)
                let names = (try? FileManager.default.contentsOfDirectory(atPath: base.path)) ?? []
                return names.filter { VaultPath.folded($0) == VaultPath.folded(part) }
                    .map { parent.isEmpty ? $0 : parent + "/" + $0 }
            }
        }
        return found.filter { !$0.isEmpty }
    }

    /// The lists name the new paths now (after a move in the app, or once ``reconcile(listed:changed:foldersChanged:)``
    /// was followed).
    public func moved(_ moves: [(from: String, to: String)]) {
        lock.withLock {
            let before = entries
            for index in entries.indices {
                let parts = VaultPath.components(entries[index].path)
                for move in moves {
                    let from = VaultPath.components(move.from)
                    guard parts.count >= from.count, Array(parts.prefix(from.count)) == from else { continue }
                    let rest = parts.dropFirst(from.count)
                    entries[index].path = (VaultPath.components(move.to) + rest).joined(separator: "/")
                    entries[index].found = nil
                    break
                }
            }
            if entries != before { save() }
        }
    }

    /// Finds the listed folders that are not where they were: by their identity, or else, for a folder that is gone,
    /// as a new folder with at least half of its files.
    private func locate(_ wanted: Set<String>, searchLost: Bool) {
        let missing = entries.indices.filter { index in
            let entry = entries[index]
            guard wanted.contains(Self.key(entry.path)), searchLost || !entry.lost else { return false }
            return mark(entry.found ?? entry.path) != entry.mark
        }
        guard !missing.isEmpty else { return }
        let tree = contents(of: "")
        for index in missing {
            let entry = entries[index]
            if let folder = tree.first(where: { $0.isFolder && mark($0.path) == entry.mark }) {
                entries[index].found = folder.path
                entries[index].guessed = false
                entries[index].lost = false
            } else if mark(entry.path) == nil, let folder = successor(of: entry, in: tree) {
                entries[index].found = folder
                entries[index].guessed = true
                entries[index].mark = mark(folder) ?? entry.mark
                entries[index].lost = false
            } else {
                entries[index].found = nil
                entries[index].lost = true
            }
        }
        save()
    }

    private func successor(of entry: Entry, in tree: [(path: String, isFolder: Bool)]) -> String? {
        let names = Set(entry.names.map(Self.key))
        var held: [String: Int] = [:]
        for item in tree where !item.isFolder {
            let parts = VaultPath.components(item.path)
            // Every folder above the file under which it has one of the remembered names.
            for depth in 1..<max(parts.count, 1)
            where names.contains(Self.key(parts.dropFirst(depth).joined(separator: "/"))) {
                held[parts.prefix(depth).joined(separator: "/"), default: 0] += 1
            }
        }
        return
            held.filter { folder, count in
                count * 2 >= names.count && (mark(folder)?.created ?? 0) >= entry.seen - 1
            }
            .max { ($0.value, $1.key) < ($1.value, $0.key) }?.key
    }

    /// The files and folders under `folder`, relative to it. What the vault ignores is left out; hidden folders that
    /// are content of the vault are not.
    private func contents(of folder: String) -> [(path: String, isFolder: Bool)] {
        let base = folder.isEmpty ? root : root.appendingPathComponent(folder)
        guard let enumerator = FileManager.default.enumerator(atPath: base.path) else { return [] }
        var result: [(path: String, isFolder: Bool)] = []
        while let path = enumerator.nextObject() as? String {
            let type = enumerator.fileAttributes?[.type] as? FileAttributeType
            let inVault = folder.isEmpty ? path : folder + "/" + path
            if vault.isExcluded(inVault, isDirectory: type == .typeDirectory) {
                if type == .typeDirectory { enumerator.skipDescendants() }
                continue
            }
            result.append((path, type == .typeDirectory))
        }
        return result
    }

    /// The identity of the folder at `path`; `nil` when there is no folder.
    private func mark(_ path: String) -> Mark? {
        var info = stat()
        guard lstat(root.appendingPathComponent(path).path, &info) == 0,
            info.st_mode & mode_t(S_IFMT) == mode_t(S_IFDIR)
        else { return nil }
        #if canImport(Darwin)
        let created = Double(info.st_birthtimespec.tv_sec) + Double(info.st_birthtimespec.tv_nsec) / 1e9
        #else
        // No creation date here; the app, which needs it, does not run on this system.
        let created = 0.0
        #endif
        return Mark(
            device: UInt64(truncatingIfNeeded: info.st_dev), inode: UInt64(truncatingIfNeeded: info.st_ino),
            created: created)
    }

    private func save() {
        try? FileManager.default.createDirectory(
            at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder().encode(entries).write(to: file, options: .atomic)
    }

    private static func key(_ path: String) -> String {
        VaultPath.components(path).map(VaultPath.folded).joined(separator: "/")
    }

    private static func related(_ first: String, _ second: String) -> Bool {
        let a = key(first) + "/"
        let b = key(second) + "/"
        return a.hasPrefix(b) || b.hasPrefix(a)
    }
}
