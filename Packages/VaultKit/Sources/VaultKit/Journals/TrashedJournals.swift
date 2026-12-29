import Foundation

#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

// A journal in the trash keeps its mark (ADR 0015). The mark of a journal whose folder is gone lies in the reserved
// folder `.trash/.trash-journals/`, a file like those of `.note62/journals/` and named after the path the journal had.
// Every way into the trash and out of it goes through `Vault.moveToTrash` and `Vault.restoreFromTrash`, so the app,
// the synchronization and the servers follow one rule. A single entry of a journal that is still there needs nothing:
// the mark of the vault speaks for it.

extension JournalStore {
    static func trashed(in vault: Vault) -> JournalStore {
        JournalStore(vault: vault, components: [Vault.trashFolderName, TrashLedger.journalsName])
    }

    /// Whether there is any mark, readable or not. A folder that cannot be listed may have one.
    var hasFiles: Bool { fileNames() != [] }

    /// Whether the mark of exactly this path is there and cannot be understood (or is not downloaded).
    func isUnreadable(_ path: String) -> Bool {
        let name = Self.identifier(for: path) + ".json"
        guard let names = fileNames() else { return true }
        guard names.contains(name) || names.contains("." + name + ".icloud") else { return false }
        return !marks().journals.contains { $0.path == VaultPath.components(path).joined(separator: "/") }
    }

    /// Puts the mark of a journal that leaves the vault among those of the trash (`self`). A mark of the same path that
    /// something in the trash still needs is another journal of that name: the more careful of the two holds.
    func keep(_ mark: [String: Any], of path: String) throws {
        let old = object(of: path)
        let kept = vault.trashOrigins().holds(path) ? Self.careful(old, mark) : mark
        // A clean-up may remove the empty folder of the marks right now: once more.
        do { try write(kept, for: path) } catch { try write(kept, for: path) }
    }

    /// The more careful of two marks of one path; one that is not there does not count.
    static func careful(_ first: [String: Any], _ second: [String: Any]) -> [String: Any] {
        guard !first.isEmpty, let a = try? encode(first), let b = try? encode(second), let both = merged(a, b),
            let object = try? JSONSerialization.jsonObject(with: both) as? [String: Any]
        else { return second }
        return object
    }

    /// Call before the file `name` of `.note62/journals/` is removed because the journal went away on another device:
    /// what of the journal is in the trash keeps the mark.
    public func keepForTrash(markNamed name: String) throws {
        guard let journal = marks().journals.first(where: { Self.identifier(for: $0.path) + ".json" == name })
        else { return }
        try keepForTrash(journal.path)
    }

    /// Leaves the mark to what is in the trash of the journal, if anything is.
    func keepForTrash(_ path: String) throws {
        let mark = object(of: path)
        guard !mark.isEmpty, vault.trashOrigins().holds(path) else { return }
        try Self.trashed(in: vault).keep(mark, of: path)
    }

    /// Removes every file and the folder of the marks (only when it is empty).
    func removeAllFiles() {
        guard let directory = try? vault.openDirectory(components, create: false, path: "") else { return }
        for name in fileNames() ?? [] { _ = unlinkat(directory, name, 0) }
        close(directory)
        removeEmptyFolder()
    }

    func removeEmptyFolder() {
        guard let parent = try? vault.openDirectory(Array(components.dropLast()), create: false, path: "") else {
            return
        }
        defer { close(parent) }
        _ = unlinkat(parent, components[components.count - 1], AT_REMOVEDIR)
    }

    /// The files of the folder; `nil` when it is there and cannot be listed.
    func fileNames() -> [String]? {
        let folder = vault.rootURL.appendingPathComponent(components.joined(separator: "/")).path
        if let names = try? FileManager.default.contentsOfDirectory(atPath: folder) { return names }
        var status = stat()
        return lstat(folder, &status) != 0 && errno == ENOENT ? [] : nil
    }
}

/// Where the things in the trash come from.
struct TrashOrigins {
    /// The comparable paths of the files and of the items that were trashed.
    var known: Set<String> = []
    /// The trashed folders: where they were (comparable) and where they are (folded).
    var folders: [(origin: String, key: String)] = []
    /// Everything in the trash, by folded path.
    var present: Set<String> = []
    /// Something is there and nobody noted from where.
    var hasUnknown = false

    var isEmpty: Bool { known.isEmpty && !hasUnknown }

    /// Whether something in the trash is, or was in, the journal. In doubt it is.
    func holds(_ journal: String) -> Bool {
        let journal = JournalStore.comparable(journal)
        return hasUnknown || known.contains { JournalStore.isWithin($0, journal) }
            // An empty journal in a trashed folder.
            || folders.contains {
                let below = String(journal.unicodeScalars.dropFirst($0.origin.unicodeScalars.count))
                return JournalStore.isWithin(journal, $0.origin) && present.contains($0.key + below)
            }
    }
}

extension Vault {
    // MARK: - Into the trash

    /// Runs `move`, which moves the item at `path` into the trash, and takes the marks of the journals in it along: they
    /// are among the marks of the trash before the folder is there, and leave the vault after it. A mark that cannot
    /// be kept stops the move.
    func takingJournals(of path: String, locked: Bool, _ move: () throws -> String) throws -> String {
        let live = JournalStore(vault: self)
        let going = live.journals(atOrBelow: path).map { (path: $0, mark: live.object(of: $0)) }
        guard !going.isEmpty else { return try move() }
        let kept = JournalStore.trashed(in: self)
        var before: [(path: String, mark: [String: Any])] = []
        let target: String
        do {
            for journal in going {
                before.append((journal.path, kept.object(of: journal.path)))
                try kept.keep(journal.mark, of: journal.path)
            }
            target = try move()
        } catch {
            for old in before { kept.putBack(old.mark, of: old.path) }
            kept.removeEmptyFolder()
            throw error
        }
        // Without the lock a clean-up may have found the mark before its folder was there.
        if !locked { for journal in going { try? kept.keep(journal.mark, of: journal.path) } }
        // A mark that cannot be removed does no harm: a mark without a folder is no journal.
        for journal in going { try? live.delete(journal.path) }
        return target
    }

    // MARK: - Out of the trash

    /// Runs `move`, which moves the item at `trashPath` to `destination`, and gives the journals it belongs to, or
    /// has in it, their marks back before it does: at no moment are they ordinary folders that agents read. Call under
    /// the lock of the trash.
    ///
    /// - Throws: ``VaultError/alreadyExists(_:)`` with the path of the journal when an ordinary folder has its name:
    ///   that one does not become a journal, and nothing of a journal comes into it.
    func returningJournals(
        _ trashPath: String, to destination: String, isFolder: Bool, _ move: () throws -> Void
    ) throws {
        let kept = JournalStore.trashed(in: self)
        guard kept.hasFiles else { return try move() }
        let live = JournalStore(vault: self)
        var takeBack: [() -> Void] = []
        var settled: [String] = []
        do {
            for journal in try returning(trashPath, to: destination, isFolder: isFolder, kept: kept) {
                guard let place = try placeForMark(of: journal.to, live: live) else { continue }
                let old = live.object(of: place)
                var mark = kept.object(of: journal.from)
                mark["path"] = place
                takeBack.append { live.putBack(old, of: place) }
                try live.write(JournalStore.careful(old, mark), for: place)
                if let protection = protectionToFollow(from: journal.from, to: place) {
                    takeBack.append { protection.putBack([:], of: place) }
                    try protection.write(["version": 1, "path": place], for: place)
                }
                if JournalStore.comparable(journal.from) == JournalStore.comparable(place) {
                    settled.append(journal.from)
                }
            }
            try move()
        } catch {
            for step in takeBack.reversed() { step() }
            throw error
        }
        // It is the same journal again: from now on its mark in the vault speaks for what is left in the trash.
        for path in settled { try? kept.delete(path) }
        pruneTrashedJournals()
    }

    /// The journals an item of the trash takes along: the path each had and the one it gets.
    private func returning(
        _ trashPath: String, to destination: String, isFolder: Bool, kept: JournalStore
    ) throws -> [(from: String, to: String)] {
        let origin = try originInTrash(trashPath)
        let parts = VaultPath.components(origin)
        let target = VaultPath.components(destination)
        let marks = kept.marks()
        // Which journal an unreadable mark belongs to is told by its name only.
        let isUnclear =
            marks.isDamaged
            && (isFolder
                || (1...max(parts.count, 1)).contains {
                    kept.isUnreadable(parts.prefix($0).joined(separator: "/"))
                })
        guard !isUnclear else {
            throw VaultError.io(path: trashPath, message: "The settings of a journal in the trash cannot be read.")
        }
        return try marks.journals.compactMap { journal in
            let count = VaultPath.components(journal.path).count
            if JournalStore.isWithin(JournalStore.comparable(origin), JournalStore.comparable(journal.path)) {
                let depth = parts.count - count
                guard target.count > depth else { throw VaultError.invalidPath(destination) }
                return (journal.path, target.dropLast(depth).joined(separator: "/"))
            }
            guard isFolder,
                JournalStore.isWithin(JournalStore.comparable(journal.path), JournalStore.comparable(origin))
            else { return nil }
            let below = VaultPath.components(journal.path).dropFirst(parts.count)
            // A journal of the folder that went to the trash by itself is another item.
            let inTrash = rootURL.path + "/" + ([trashPath] + below).joined(separator: "/")
            guard try FileKind.inspect(path: inTrash) == .directory else { return nil }
            return (journal.path, (target + below).joined(separator: "/"))
        }
    }

    /// Where the mark of a journal that comes to `path` is written; `nil` when it needs none, because the place is a
    /// journal, or lies in one, whose settings stay.
    private func placeForMark(of path: String, live: JournalStore) throws -> String? {
        guard live.fileNames() != nil else {
            throw VaultError.io(path: path, message: "The settings of the journals cannot be read.")
        }
        let target = JournalStore.comparable(path)
        if let there = live.marks().journals.first(where: {
            JournalStore.isWithin(target, JournalStore.comparable($0.path))
        }) {
            // A mark that lost its folder is no journal: the two marks meet.
            let isLeft = JournalStore.comparable(there.path) == target && live.isGone(there.path)
            return isLeft ? there.path : nil
        }
        if live.isUnreadable(path) { return nil }
        let folder = rootURL.path + "/" + path
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []
        if names.contains(where: { $0 != ".DS_Store" }) { throw VaultError.alreadyExists(path) }
        return path
    }

    /// The store of the protected folders (docs/16) when the journal was protected and its new place is not. Its marks
    /// have the same names as those of the journals.
    private func protectionToFollow(from old: String, to new: String) -> JournalStore? {
        let access = JournalAgentAccess(vault: self)
        guard let folders = access.protectedFolders(),
            folders.contains(where: { JournalAgentAccess.isWithin(old, $0) }),
            !folders.contains(where: { JournalAgentAccess.isWithin(new, $0) })
        else { return nil }
        return JournalStore(vault: self, components: [Self.metadataFolderName, "locked-folders"])
    }

    /// The path the item had before it went to the trash; the one it has there when nobody noted it.
    private func originInTrash(_ trashPath: String) throws -> String {
        let parts = VaultPath.components(trashPath)
        let below = Array(parts.dropFirst())
        var names = NameIndex()
        let (directory, live) = try openTrashChain(parts, names: &names)
        close(directory)
        let ledger = loadTrashLedger()
        guard !ledger.isIncomplete else {
            throw VaultError.io(path: trashPath, message: "The notes of the trash cannot be read.")
        }
        return ledger.origin(ofTrashed: below, live: live) ?? below.joined(separator: "/")
    }

    // MARK: - What is left

    /// Removes the marks of the trash that nothing in it needs any more. Call under the lock of the trash.
    func pruneTrashedJournals() {
        let kept = JournalStore.trashed(in: self)
        guard kept.hasFiles else { return kept.removeEmptyFolder() }
        let origins = trashOrigins()
        guard !origins.isEmpty else { return kept.removeAllFiles() }
        for journal in kept.marks().journals where !origins.holds(journal.path) { try? kept.delete(journal.path) }
        kept.removeEmptyFolder()
    }

    /// Restores `trashPath` to `original`, or, when that is taken, under the nearest free name
    /// (`name (obnoveno).ext`, numbered if needed). When an ordinary folder has the name of the journal the item
    /// belongs to, the journal gets the other name. `isFree` can refuse a path (false: it is taken).
    /// Returns where the item is.
    public func restoreFromTrash(
        _ trashPath: String, near original: String, isFree: (String) throws -> Bool = { _ in true }
    ) throws -> String {
        var (base, path, level, counter) = (original, original, 0, 0)
        for _ in 0..<1000 {
            do {
                guard try isFree(path) else { throw VaultError.alreadyExists(path) }
                try restoreFromTrash(trashPath, to: path)
                removeEmptyTrashFolders()
                return path
            } catch VaultError.alreadyExists(let taken) {
                let takenLevel = VaultPath.components(taken).count
                if takenLevel != level {
                    // A folder above gets another name: what is in it can have its own again.
                    base = takenLevel < level ? original : path
                    (level, counter) = (takenLevel, 0)
                }
                counter += 1
                let name = VaultPath.components(base).prefix(level).joined(separator: "/")
                path = Self.restoredPath(base, taken: name, counter)
            }
        }
        throw VaultError.noFreeName(original)
    }

    /// `path` with another name for `taken`, which is the path itself or a folder above it.
    static func restoredPath(_ path: String, taken: String, _ counter: Int) -> String {
        var parts = VaultPath.components(path)
        let index = VaultPath.components(taken).count - 1
        guard parts.indices.contains(index) else { return path }
        let name = parts[index]
        let label = counter == 1 ? " (obnoveno)" : " (obnoveno \(counter))"
        let dot = index == parts.count - 1 ? name.unicodeScalars.lastIndex(of: ".") : nil
        if let dot, dot != name.unicodeScalars.startIndex {
            parts[index] = String(name.unicodeScalars[..<dot]) + label + String(name.unicodeScalars[dot...])
        } else {
            parts[index] = name + label
        }
        return parts.joined(separator: "/")
    }
}

extension JournalAgentAccess {
    /// The journals in the trash that are closed to agents, by the path they had. A mark there that cannot be read
    /// closes the whole trash.
    public func closedInTrash() -> Closed { read(JournalStore.trashed(in: vault).marks()) }
}
