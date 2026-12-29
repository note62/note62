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
//
// What cannot be read or written means refuse and change nothing (`VaultError.journalMarksUnavailable`). Only what
// comes after the move is best effort, and there a failure leaves a mark too many, never one too few.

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

    /// The mark of the journal at `path`; empty only when it is confirmed that there is none.
    func mark(of path: String) throws -> [String: Any] {
        let data: Data
        do {
            data = try read(Self.identifier(for: path) + ".json")
        } catch VaultError.notFound {
            return [:]
        } catch {
            throw VaultError.journalMarksUnavailable(path)
        }
        guard Self.settings(data)?.path == VaultPath.components(path).joined(separator: "/"),
            let mark = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { throw VaultError.journalMarksUnavailable(path) }
        return mark
    }

    /// Writes the mark, or says that it cannot be.
    func put(_ mark: [String: Any], of path: String) throws {
        do { try write(mark, for: path) } catch { throw VaultError.journalMarksUnavailable(path) }
    }

    /// Puts the mark of a journal that leaves the vault among those of the trash (`self`). A mark of the same path that
    /// something in the trash still needs is another journal of that name: the more careful of the two holds.
    func keep(_ mark: [String: Any], of path: String) throws {
        let kept = vault.trashOrigins().holds(path) ? try Self.careful(self.mark(of: path), mark, at: path) : mark
        // A clean-up may remove the empty folder of the marks right now: once more.
        do { try put(kept, of: path) } catch { try put(kept, of: path) }
    }

    /// The more careful of two marks of the path; one that is not there does not count.
    static func careful(
        _ first: [String: Any], _ second: [String: Any], at path: String
    ) throws -> [String: Any] {
        guard !first.isEmpty else { return second }
        guard let both = merged(try encode(first), try encode(second)),
            let object = try JSONSerialization.jsonObject(with: both) as? [String: Any]
        else { throw VaultError.journalMarksUnavailable(path) }
        return object
    }

    /// Call before the file `name` of `.note62/journals/` is removed because the journal went away on another device:
    /// what of the journal is in the trash keeps the mark. Throws when it cannot, also when the mark cannot be read and
    /// something in the trash may need it: the file must stay then.
    public func keepForTrash(markNamed name: String) throws {
        let data: Data
        do {
            data = try read(name)
        } catch VaultError.notFound {
            return
        } catch {
            throw VaultError.journalMarksUnavailable(name)
        }
        if let journal = Self.settings(data), Self.identifier(for: journal.path) + ".json" == name {
            return try keepForTrash(journal.path)
        }
        guard vault.trashOrigins().isEmpty else { throw VaultError.journalMarksUnavailable(name) }
    }

    /// Leaves the mark to what is in the trash of the journal, if anything is.
    func keepForTrash(_ path: String) throws {
        let mark = try mark(of: path)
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

    func hasMark(of path: String) -> Bool {
        guard let mark = try? mark(of: path) else { return false }
        return !mark.isEmpty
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
    /// be read or kept stops the move. `move` is told whether the item may only go when its place is noted: without the
    /// note nobody would find the mark that belongs to it.
    func takingJournals(
        of path: String, locked: Bool, _ move: (_ mustNote: Bool) throws -> String
    ) throws -> String {
        let live = JournalStore(vault: self)
        let marks = live.marks()
        guard FileKind.of(path: rootURL.path + "/" + path) == .directory else {
            return try move(isInJournal(path, marks: marks))
        }
        // Which folder an unreadable mark belongs to is not known.
        guard !marks.isDamaged else { throw VaultError.journalMarksUnavailable(path) }
        let going = try live.journals(atOrBelow: path).map { (path: $0, mark: try live.mark(of: $0)) }
        guard !going.isEmpty else { return try move(isInJournal(path, marks: marks)) }
        // The place could be noted, but not found again.
        let ledger = loadTrashLedger()
        guard !ledger.isIncomplete, !ledger.isForeign else { throw VaultError.journalMarksUnavailable(path) }
        let kept = JournalStore.trashed(in: self)
        var before: [(path: String, mark: [String: Any])] = []
        let target: String
        do {
            for journal in going {
                before.append((journal.path, try kept.mark(of: journal.path)))
                try kept.keep(journal.mark, of: journal.path)
            }
            target = try move(true)
        } catch {
            for old in before { kept.putBack(old.mark, of: old.path) }
            kept.removeEmptyFolder()
            throw error
        }
        for journal in going {
            // Without the lock a clean-up may have found the mark before its folder was there.
            if !locked && !kept.hasMark(of: journal.path) { try? kept.keep(journal.mark, of: journal.path) }
            // The mark of the vault goes only when the trash has it. One that stays does no harm: a mark without a folder
            // is no journal, and the folder finds it when it comes back.
            if kept.hasMark(of: journal.path) { try? live.delete(journal.path) }
        }
        return target
    }

    /// Whether the item is, or lies in, a journal. When the marks cannot be read, it may be.
    func isInJournal(_ path: String, marks: JournalMarks) -> Bool {
        let path = JournalStore.comparable(path)
        return marks.isDamaged
            || marks.journals.contains { JournalStore.isWithin(path, JournalStore.comparable($0.path)) }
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
                let old = try live.mark(of: place)
                var mark = try kept.mark(of: journal.from)
                guard !mark.isEmpty else { throw VaultError.journalMarksUnavailable(journal.from) }
                mark["path"] = place
                takeBack.append { live.putBack(old, of: place) }
                try live.put(try JournalStore.careful(old, mark, at: place), of: place)
                if let protection = try protectionToFollow(from: journal.from, to: place) {
                    takeBack.append { protection.putBack([:], of: place) }
                    try protection.put(["version": 1, "path": place], of: place)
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
            throw VaultError.journalMarksUnavailable(trashPath)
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
            let kind: FileKind
            do { kind = try FileKind.inspect(path: inTrash) } catch {
                throw VaultError.journalMarksUnavailable(trashPath)
            }
            guard kind == .directory else { return nil }
            return (journal.path, (target + below).joined(separator: "/"))
        }
    }

    /// Where the mark of a journal that comes to `path` is written; `nil` when it needs none, because the place is a
    /// journal, or lies in one, whose settings stay.
    private func placeForMark(of path: String, live: JournalStore) throws -> String? {
        let marks = live.marks()
        guard !marks.isDamaged else { throw VaultError.journalMarksUnavailable(path) }
        let target = JournalStore.comparable(path)
        if let there = marks.journals.first(where: {
            JournalStore.isWithin(target, JournalStore.comparable($0.path))
        }) {
            // A mark that lost its folder is no journal: the two marks meet.
            let isLeft = JournalStore.comparable(there.path) == target && live.isGone(there.path)
            return isLeft ? there.path : nil
        }
        guard !live.isGone(path) else { return path }
        let folder = rootURL.path + "/" + path
        guard FileKind.of(path: folder) == .directory else { throw VaultError.alreadyExists(path) }
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: folder) else {
            throw VaultError.journalMarksUnavailable(path)
        }
        if names.contains(where: { $0 != ".DS_Store" }) { throw VaultError.alreadyExists(path) }
        return path
    }

    /// The store of the protected folders (docs/16) when the journal was protected and its new place is not. Its marks
    /// have the same names as those of the journals.
    private func protectionToFollow(from old: String, to new: String) throws -> JournalStore? {
        // At its old place the mark of the protection is still there.
        guard JournalStore.comparable(old) != JournalStore.comparable(new) else { return nil }
        guard let folders = JournalAgentAccess(vault: self).protectedFolders() else {
            throw VaultError.journalMarksUnavailable(old)
        }
        guard folders.contains(where: { JournalAgentAccess.isWithin(old, $0) }),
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
        // Notes of a newer version cannot be read either.
        guard !ledger.isIncomplete, !ledger.isForeign else { throw VaultError.journalMarksUnavailable(trashPath) }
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
        // How many times the name at each level of the path was taken. A folder never gets a number again that it had,
        // and what is in it starts with its own name in every new one, so no path is tried twice.
        var taken: [Int: Int] = [:]
        for _ in 0..<1000 {
            let path = taken.reduce(original) { Self.restoredPath($0, level: $1.key, number: $1.value) }
            do {
                guard try isFree(path) else { throw VaultError.alreadyExists(path) }
                try restoreFromTrash(trashPath, to: path)
                removeEmptyTrashFolders()
                return path
            } catch VaultError.alreadyExists(let name) {
                let level = VaultPath.components(name).count
                taken = taken.filter { $0.key <= level }
                taken[level, default: 0] += 1
            }
        }
        throw VaultError.noFreeName(original)
    }

    /// `path` with another name at `level` (1 is the top one): the name of the item or of a folder above it.
    static func restoredPath(_ path: String, level: Int, number counter: Int) -> String {
        var parts = VaultPath.components(path)
        let index = level - 1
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
