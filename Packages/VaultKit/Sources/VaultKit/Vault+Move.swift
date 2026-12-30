import Foundation

extension Vault {
    // MARK: Move, rename, trash

    /// Moves or renames a file or folder. Fails with ``VaultError/alreadyExists(_:)`` when the destination
    /// exists (except for a change of letter case of the same item on a case-insensitive volume) or lies inside
    /// the source. Missing destination folders are created.
    ///
    /// The rename is atomic and never replaces: of several concurrent moves to one destination exactly one
    /// succeeds, the others fail and keep their source (see ``AtomicMove``). Across file systems (a mount
    /// point inside the vault) it fails with ``VaultError/io(path:message:)`` (`EXDEV`).
    public func move(from source: String, to destination: String) throws {
        // The rename and the update of the folder roles are one step, so concurrent moves of one folder change
        // the roles in the order the folders were really moved.
        try serializingFolderRoles(requireLock: false) { locked in
            // The roles carry the spelling of the directory listing; the caller may name the folder differently
            // on a case-insensitive volume.
            let actualSource = actualSpelling(of: source)
            // A placeholder cannot be moved as the file it stands for, and nothing is moved onto one.
            if CloudPlaceholder.standsIn(for: rootURL.appendingPathComponent(source).path) {
                try requireDownloaded(source)
            }
            if CloudPlaceholder.standsIn(for: rootURL.appendingPathComponent(destination).path) {
                throw VaultError.alreadyExists(destination)
            }
            let takesNewJournals = isDefaultNewJournalsFolder(actualSource)
            let templates = locked ? templateSettings(beforeMoving: actualSource) : nil
            try performMove(from: source, to: destination)
            let actualDestination = actualSpelling(of: destination)
            followFolderRoles(
                from: actualSource, to: actualDestination, locked: locked, takesNewJournals: takesNewJournals)
            // The home page follows every move, also one of an agent through the server (no window sees it).
            if locked {
                let moves = [(from: actualSource, to: actualDestination)]
                try? applyHomePageChange { $0.following(moves) }
                try? applyQuickNoteChange { QuickNote.following($0, moves) }
                followTemplates(templates, from: actualSource, to: actualDestination)
            }
        }
    }

    private func performMove(from source: String, to destination: String) throws {
        _ = try url(for: source)
        // A symbolic link at the destination is an occupied name (`alreadyExists`), never followed or replaced.
        _ = try resolve(destination, allowTrash: false, finalMayBeLink: true)
        let fromParts = try VaultPath.validatedComponents(source)
        let toParts = try VaultPath.validatedComponents(destination)
        let fromDirectory = try openDirectory(Array(fromParts.dropLast()), create: false, path: source)
        defer { close(fromDirectory) }
        let from = AtomicMove.Location(directory: fromDirectory, name: fromParts[fromParts.count - 1])
        var sourceInfo = stat()
        guard fstatat(from.directory, from.name, &sourceInfo, AT_SYMLINK_NOFOLLOW) == 0 else {
            throw VaultError.notFound(source)
        }
        if VaultPath.isDescendant(destination, of: source) { throw VaultError.invalidPath(destination) }
        let toDirectory = try openDirectory(Array(toParts.dropLast()), create: true, path: destination)
        defer { close(toDirectory) }
        let to = AtomicMove.Location(directory: toDirectory, name: toParts[toParts.count - 1])
        do {
            var destinationInfo = stat()
            if fstatat(to.directory, to.name, &destinationInfo, AT_SYMLINK_NOFOLLOW) == 0 {
                // Only a rename that differs in letter case (or Unicode normalization) from the source can be the
                // very same item on a case-insensitive volume. Two hard links to one inode have different names
                // and are two items: that is `alreadyExists`, not a rename.
                let sameItem =
                    sourceInfo.st_ino == destinationInfo.st_ino && sourceInfo.st_dev == destinationInfo.st_dev
                guard sameItem, Self.differsOnlyInCase(source, destination) else {
                    throw VaultError.alreadyExists(destination)
                }
                try AtomicMove.renameSameItem(from: from, to: to)
            } else {
                try AtomicMove.renameWithoutReplacing(
                    from: from, to: to, isDirectory: sourceInfo.st_mode & mode_t(S_IFMT) == mode_t(S_IFDIR),
                    lockPath: moveLockPath)
            }
        } catch let failure as POSIXFailure {
            throw mapMoveFailure(failure, source: source, destination: destination)
        }
    }

    var moveLockPath: String { rootURL.path + "/" + Self.metadataFolderName + "/move.lock" }

    func mapMoveFailure(_ failure: POSIXFailure, source: String, destination: String) -> VaultError {
        switch failure.code {
        case EEXIST, ENOTEMPTY: return .alreadyExists(destination)
        case ENOENT: return .notFound(source)
        default: return .io(path: source, message: failure.message)
        }
    }

    /// The path with every component spelled as the directory has it: on a case-insensitive volume `notes/plan.md`
    /// is the file `Notes/Plan.md`. The other spelling is only used when the file system says that both lead to the
    /// same item (same device and inode, checked for the longest part of the path that exists); on a case-sensitive
    /// volume `notes/plan.md` is another file than `Notes/Plan.md` and stays as it was given. For keys that are
    /// compared with the paths a scan or the watcher reports.
    public func actualPath(of path: String) -> String {
        let candidate = actualSpelling(of: path)
        guard candidate != path else { return path }
        let given = VaultPath.components(path)
        let actual = VaultPath.components(candidate)
        guard given.count == actual.count else { return path }
        for length in stride(from: given.count, to: 0, by: -1) {
            var first = stat()
            guard stat(rootURL.path + "/" + given[..<length].joined(separator: "/"), &first) == 0 else { continue }
            var second = stat()
            guard stat(rootURL.path + "/" + actual[..<length].joined(separator: "/"), &second) == 0,
                first.st_dev == second.st_dev, first.st_ino == second.st_ino
            else { return path }
            return candidate
        }
        return path
    }

    /// Moves a file or folder into `.trash/` at the vault root, keeping its relative path
    /// (`Notes/a.md` becomes `.trash/Notes/a.md`); a name collision gets a numeric suffix
    /// (`a 2.md`). Returns the path inside the trash, relative to the vault root. Like ``move(from:to:)`` the
    /// rename is atomic and never replaces; losing a race for a trash name just picks the next free one.
    ///
    /// The moment it got into the trash (`moment`, the clock of the caller) is noted in the ledger of the trash
    /// (`.trash/.trash-times.log`, see `TrashLedger`) before the rename, which the emptying after 30 days goes by.
    ///
    /// The marks of the journals in the item go with it (`TrashedJournals.swift`); when one cannot, nothing is moved.
    @discardableResult
    public func moveToTrash(_ path: String, at moment: Date = Date()) throws -> String {
        try serializingFolderRoles(requireLock: false) { locked in
            let actualPath = actualSpelling(of: path)
            // The lock of the trash is held over the note and the rename, so a listing or an emptying that runs
            // at the same time sees either neither or both.
            // The lock is only tried for a moment: behind a long listing or emptying the move goes on without it
            // (what is not noted is first seen later, which only delays its emptying).
            let target = try withTrashLock(briefly: true) { held in
                try takingJournals(of: actualPath, locked: held) { mustNote in
                    try performMoveToTrash(path) {
                        let isNoted = noteTrashed($0, at: moment, identity: $1, origin: actualPath, locked: held)
                        if mustNote && !isNoted { throw VaultError.journalMarksUnavailable(path) }
                    }
                }
            }
            followFolderRoles(from: actualPath, to: nil, locked: locked)
            return target
        }
    }

    /// Like ``moveToTrash(_:at:)`` for a note, but only while the note still has the content the caller saw: `expected`
    /// is compared with the file as ``readNote(at:maxBytes:)`` returns it, after ``NoteText/normalized(_:)`` on both
    /// sides (line endings and the final newline do not count as a change).
    ///
    /// The check is not a separate step in front of the move: the note is moved into the trash in one atomic step
    /// and what was moved is checked afterwards; on a difference it is put back, so a save that came in between is
    /// never taken out of the vault. If the name was taken again meanwhile, the newer content stays in the trash.
    /// - Throws: ``VaultError/conflict(_:)`` when the note differs from `expected`, ``VaultError/notFound(_:)`` when it
    ///   does not exist, ``VaultError/invalidPath(_:)`` for what is not a regular file.
    @discardableResult
    public func moveToTrash(
        _ path: String, ifUnchangedFrom expected: String, at moment: Date = Date()
    ) throws -> String {
        try serializingFolderRoles(requireLock: false) { locked in
            let actualPath = actualSpelling(of: path)
            let mustNote = isInJournal(actualPath, marks: JournalStore(vault: self).marks())
            let target = try withTrashLock(briefly: true) { held in
                try performMoveToTrash(path) {
                    let isNoted = noteTrashed($0, at: moment, identity: $1, origin: actualPath, locked: held)
                    if mustNote && !isNoted { throw VaultError.journalMarksUnavailable(path) }
                }
            }
            let wantedBytes = Array(NoteText.normalized(expected, at: path).utf8)
            let trashed = rootURL.path + "/" + target
            let matches =
                FileKind.of(path: trashed) == .file
                && (try? Data(contentsOf: URL(fileURLWithPath: trashed))).map { data in
                    data == Data(wantedBytes)
                        || NoteText.decode(data).map { Array(NoteText.normalized($0, at: path).utf8) } == wantedBytes
                } == true
            guard matches else {
                try? performRestoreFromTrash(target, to: path)
                throw VaultError.conflict(path)
            }
            followFolderRoles(from: actualPath, to: nil, locked: locked)
            return target
        }
    }

    /// Puts an item that `performMoveToTrash` has just moved back; never replaces what is at `path` now.
    private func performRestoreFromTrash(_ trashPath: String, to path: String) throws {
        let fromParts = try VaultPath.validatedComponents(trashPath)
        let toParts = try VaultPath.validatedComponents(path)
        let fromDirectory = try openDirectory(Array(fromParts.dropLast()), create: false, path: trashPath)
        defer { close(fromDirectory) }
        let toDirectory = try openDirectory(Array(toParts.dropLast()), create: true, path: path)
        defer { close(toDirectory) }
        try AtomicMove.renameWithoutReplacing(
            from: AtomicMove.Location(directory: fromDirectory, name: fromParts[fromParts.count - 1]),
            to: AtomicMove.Location(directory: toDirectory, name: toParts[toParts.count - 1]),
            isDirectory: false, lockPath: moveLockPath)
    }

    private func performMoveToTrash(
        _ path: String, willMove: (String, TrashLedger.Identity) throws -> Void
    ) throws -> String {
        _ = try url(for: path)
        let parts = try VaultPath.validatedComponents(path)
        let fromDirectory = try openDirectory(Array(parts.dropLast()), create: false, path: path)
        defer { close(fromDirectory) }
        let from = AtomicMove.Location(directory: fromDirectory, name: parts[parts.count - 1])
        var sourceInfo = stat()
        guard fstatat(from.directory, from.name, &sourceInfo, AT_SYMLINK_NOFOLLOW) == 0 else {
            throw VaultError.notFound(path)
        }
        let isDirectory = sourceInfo.st_mode & mode_t(S_IFMT) == mode_t(S_IFDIR)
        try requireUsableTrash()
        var vanished = 0
        for _ in 0..<Self.maximumTrashAttempts {
            let target = try trashTarget(for: parts)
            let targetParts = try VaultPath.validatedComponents(target)
            try willMove(target, TrashLedger.Identity(sourceInfo))
            let toDirectory = try openDirectory(Array(targetParts.dropLast()), create: true, path: target)
            defer { close(toDirectory) }
            do {
                try AtomicMove.renameWithoutReplacing(
                    from: from,
                    to: AtomicMove.Location(directory: toDirectory, name: targetParts[targetParts.count - 1]),
                    isDirectory: isDirectory, lockPath: moveLockPath)
                return target
            } catch let failure as POSIXFailure where failure.code == EEXIST || failure.code == ENOTEMPTY {
                continue  // someone took this name meanwhile: look for the next free one
            } catch let failure as POSIXFailure where failure.code == ENOENT && vanished < 5 {
                // The folder of the trash we were about to move into was removed (it was empty) when no lock
                // kept the clean-up away. The source is still there: try again.
                var again = stat()
                guard fstatat(from.directory, from.name, &again, AT_SYMLINK_NOFOLLOW) == 0 else {
                    throw mapMoveFailure(failure, source: path, destination: target)
                }
                vanished += 1
            } catch let failure as POSIXFailure {
                throw mapMoveFailure(failure, source: path, destination: target)
            }
        }
        throw VaultError.noFreeName(parts.joined(separator: "/"))
    }

    /// Path inside `.trash/` for the item. An existing item with the same name, or an existing *file* where a
    /// parent folder would have to be, gets a numeric suffix (`a 2.md`, `Notes 2/a.md`).
    private func trashTarget(for original: [String]) throws -> String {
        var parts = original
        var index = 0
        var counter = 2
        var attempts = 0
        while index < parts.count {
            attempts += 1
            guard attempts <= Self.maximumTrashAttempts else {
                throw VaultError.noFreeName(original.joined(separator: "/"))
            }
            let candidate = ([Self.trashFolderName] + parts[...index]).joined(separator: "/")
            // `lstat`, never following: a symbolic link (also a link to a folder) in the trash is just a taken
            // name, so the next free one is chosen instead of failing, and nothing is ever written through it.
            let kind = try FileKind.inspect(path: rootURL.path + "/" + candidate)
            let isLast = index == parts.count - 1
            // The names of the ledger in the root of the trash are always taken.
            let reserved = index == 0 && TrashLedger.isReserved(parts[0])
            let conflict = reserved || (isLast ? kind != .missing : (kind != .missing && kind != .directory))
            if conflict {
                parts[index] = Self.numbered(original[index], counter)
                counter += 1
            } else {
                index += 1
                counter = 2
            }
        }
        return ([Self.trashFolderName] + parts).joined(separator: "/")
    }

    /// Upper bound for the search of a free name in the trash.
    private static let maximumTrashAttempts = 10_000

    /// `.trash` must be a real folder or not exist yet; a file, link or uninspectable item is an error (the
    /// name search would otherwise never find a free slot below it).
    private func requireUsableTrash() throws {
        let trash = rootURL.path + "/" + Self.trashFolderName
        switch try FileKind.inspect(path: trash) {
        case .missing, .directory: return
        default: throw VaultError.trashUnavailable(Self.trashFolderName)
        }
    }

    private static func numbered(_ name: String, _ counter: Int) -> String {
        let base = (name as NSString).deletingPathExtension
        let ext = (name as NSString).pathExtension
        return ext.isEmpty || base.isEmpty ? "\(name) \(counter)" : "\(base) \(counter).\(ext)"
    }

    private static func differsOnlyInCase(_ a: String, _ b: String) -> Bool {
        VaultPath.folded(a).unicodeScalars.elementsEqual(VaultPath.folded(b).unicodeScalars)
            && !a.unicodeScalars.elementsEqual(b.unicodeScalars)
    }
}
