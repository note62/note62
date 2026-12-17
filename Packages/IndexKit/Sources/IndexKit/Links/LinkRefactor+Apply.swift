import Foundation
import VaultKit

/// What ``LinkRefactor/apply(_:)`` did, enough to take it back with ``LinkRefactor/undo(_:)``.
public struct LinkChangeReceipt: Sendable, Hashable {
    /// The moves in the order they were done.
    public var moves: [PlannedMove]
    /// Paths of the notes whose text changed, as they are after the moves. Locked notes (docs/16) are not here: the
    /// index does not know them, see ``lockedEditedPaths``.
    public var editedPaths: [String]
    /// The notes whose text changed, at their paths before and after the moves (not the locked ones).
    public var editedNotes: [EditedNote]
    /// The files of the locked notes whose text changed (`Folder/Note.md.n62lock`), as they are after the moves.
    public var lockedEditedPaths: [String] = []
    /// The steps keep the text of the locked notes that were rewritten (the undo needs it): such a receipt must not
    /// outlive the unlocked session.
    public var holdsLockedText: Bool { !lockedEditedPaths.isEmpty }
    /// The operation moved or rewrote locked items: taking it back needs the unlocked session as well.
    public var usesLockedNotes: Bool {
        usedLockedAccess
            || holdsLockedText
            || steps.contains {
                switch $0 {
                case .verify(_, _, let locked), .write(_, _, _, _, let locked), .depends(_, _, let locked): locked
                case .members, .move, .inventory: false
                }
            }
    }
    /// The same receipt without the text of the locked notes it rewrote (it cannot be undone any more): for what has
    /// to outlive the unlocked session in memory.
    public func discardingLockedText() -> LinkChangeReceipt {
        var result = self
        result.steps = steps.map {
            if case .write(let path, _, _, let bom, true) = $0 {
                return .write(path: path, expected: "", new: "", bom: bom, locked: true)
            }
            return $0
        }
        return result
    }
    /// Moves by the plain names the links know (the moves of the locked items are the files on the disk).
    fileprivate var logicalMoves: [PlannedMove] = []
    /// The plan was made with access to the locked notes (also when it has nothing to check or write in them, like the
    /// move of an empty protected folder): the undo needs the unlocked session as well.
    fileprivate var usedLockedAccess = false
    /// Folders the moves had to create; they are removed again when the operation is undone and they are empty.
    public var createdFolders: [String]
    fileprivate var steps: [LinkChangeStep]
}

/// A note rewritten by an operation.
public struct EditedNote: Sendable, Hashable {
    public var before: String
    public var after: String
    /// Hash of the text that was written (as the index hashes notes), to tell it from a later edit.
    public var contentHash: String
}

/// One step of the operation. Every step has an inverse, which is how the operation is rolled back.
enum LinkChangeStep: Sendable, Hashable {
    /// Replaces the text of a note; `expected` is what must be in it now (without a BOM).
    /// `locked`: the note is a locked one (docs/16), `path` is its plain name and the host reads and writes it.
    case write(path: String, expected: String, new: String, bom: Bool, locked: Bool)
    case move(from: String, to: String)
    /// Checks that a note that is only moved is the one the index knew (SHA-256 of its bytes). Does nothing else.
    case verify(path: String, hash: String, locked: Bool)
    /// Checks that the notes in a folder are the ones the plan was made for (a note that appeared since would be
    /// carried along with its links unchecked). `locked`: the locked notes in the folder count too.
    case members(folder: String, notes: [String], locked: Bool)
    /// Checks that a text the plan read for a decision (not one that is moved or rewritten) is still the same.
    case depends(path: String, hash: String, locked: Bool)
    /// Checks that the list of files of the vault is still the one the plan decided on.
    case inventory(hash: String)

    var isCheck: Bool {
        switch self {
        case .verify, .members, .depends, .inventory: return true
        case .write, .move: return false
        }
    }

    var inverse: LinkChangeStep {
        switch self {
        case .write(let path, let expected, let new, let bom, let locked):
            return .write(path: path, expected: new, new: expected, bom: bom, locked: locked)
        case .move(let from, let to): return .move(from: to, to: from)
        case .verify, .members, .depends, .inventory: return self
        }
    }

    var path: String {
        switch self {
        case .write(let path, _, _, _, _): return path
        case .move(let from, _): return from
        case .verify(let path, _, _): return path
        case .members(let folder, _, _): return folder
        case .depends(let path, _, _): return path
        case .inventory: return ""
        }
    }
}

extension LinkRefactor {
    /// Does the plan: first the notes are rewritten where they are, then the files and folders move. It is one
    /// operation: when a step fails, the steps before it are undone in the opposite order and the error says
    /// whether that worked. Nothing is done when a note is not what the plan was made from.
    @discardableResult
    public func apply(_ plan: LinkChangePlan) throws -> LinkChangeReceipt {
        var steps: [LinkChangeStep] = plan.movedFolderNotes.sorted { $0.key < $1.key }.map {
            .members(folder: $0.key, notes: $0.value, locked: plan.usesLockedNotes)
        }
        steps += plan.movedNoteHashes.sorted { $0.key < $1.key }.map {
            .verify(path: $0.key, hash: $0.value, locked: plan.lockedNotes.contains(Keys.path($0.key)))
        }
        steps += plan.dependencies.map { .depends(path: $0.path, hash: $0.hash, locked: $0.locked) }
        if let inventory = plan.inventoryHash { steps.append(.inventory(hash: inventory)) }
        steps += plan.edits.map {
            .write(
                path: $0.path, expected: $0.originalText, new: $0.newText, bom: $0.hadBOM, locked: $0.isLocked)
        }
        steps += plan.moves.map { .move(from: $0.from, to: $0.to) }
        let created = try run(steps)
        let logical = plan.usesLockedNotes ? plan.logicalMoves : plan.moves
        let map = PathMap(moves: logical.map { PathMap.Move(from: $0.from, to: $0.to) })
        let plain = plan.edits.filter { !$0.isLocked }
        var receipt = LinkChangeReceipt(
            moves: plan.moves, editedPaths: plain.map { map.apply($0.path) },
            editedNotes: plain.map {
                EditedNote(before: $0.path, after: map.apply($0.path), contentHash: noteContentHash($0.newText))
            },
            lockedEditedPaths: plan.edits.filter(\.isLocked).map { LockedOverlay.stored(map.apply($0.path)) },
            createdFolders: created,
            steps: steps)
        receipt.logicalMoves = logical
        receipt.usedLockedAccess = plan.usesLockedNotes
        return receipt
    }

    /// Takes back what ``apply(_:)`` did: the notes get their old text and the files move back. It refuses when a
    /// note has been edited since, so that nothing newer is lost. Returns the receipt of the undoing, which the app
    /// passes to the indexer like the one of ``apply(_:)`` (the tasks in the notes keep their ids).
    @discardableResult
    public func undo(_ receipt: LinkChangeReceipt) throws -> LinkChangeReceipt {
        let logical = receipt.logicalMoves.isEmpty ? receipt.moves : receipt.logicalMoves
        let map = PathMap(moves: logical.map { PathMap.Move(from: $0.from, to: $0.to) })
        var inverse: [LinkChangeStep] = []
        // A note that only moved must be what it was: an edit since then could not be adjusted to the move back.
        for case .verify(let path, let hash, let locked) in receipt.steps {
            inverse.append(.verify(path: map.apply(path), hash: hash, locked: locked))
        }
        // The notes are restored first, at the places they are now, then the files move back.
        for case .write(let path, let expected, let new, let bom, let locked) in receipt.steps {
            inverse.append(.write(path: map.apply(path), expected: new, new: expected, bom: bom, locked: locked))
        }
        for case .move(let from, let to) in receipt.steps.reversed() {
            inverse.append(.move(from: to, to: from))
        }
        _ = try run(inverse)
        removeEmpty(receipt.createdFolders)
        var originals: [String: String] = [:]
        var lockedWrites: [String] = []
        for case .write(let path, let expected, _, _, let locked) in receipt.steps {
            if locked { lockedWrites.append(path) } else { originals[Keys.path(path)] = expected }
        }
        let edited = receipt.editedNotes.map {
            EditedNote(
                before: $0.after, after: $0.before, contentHash: noteContentHash(originals[Keys.path($0.before)] ?? ""))
        }
        let moves = receipt.moves.reversed().map {
            PlannedMove(from: $0.to, to: $0.from, kind: $0.kind, reason: $0.reason)
        }
        var undone = LinkChangeReceipt(
            moves: moves, editedPaths: edited.map(\.after), editedNotes: edited,
            lockedEditedPaths: receipt.lockedEditedPaths.isEmpty ? [] : lockedWrites.map(LockedOverlay.stored),
            createdFolders: [], steps: inverse)
        undone.usedLockedAccess = receipt.usedLockedAccess
        undone.logicalMoves = logical.reversed().map {
            PlannedMove(from: $0.to, to: $0.from, kind: $0.kind, reason: $0.reason)
        }
        return undone
    }

    // MARK: Running steps

    /// Runs the steps; returns the folders that were created for the destinations of moves.
    private func run(_ steps: [LinkChangeStep]) throws -> [String] {
        try preflight(steps)
        var done: [LinkChangeStep] = []
        var created: [String] = []
        for step in steps {
            do {
                if case .move(_, let to) = step { created += missingFolders(above: to) }
                try perform(step)
                done.append(step)
            } catch {
                let problems = rollBack(done)
                removeEmpty(created)
                let note = problems.map { " Rolling back failed: \($0)" } ?? ""
                throw LinkRefactorError.failed(
                    path: step.path, message: Self.describe(error) + note, rolledBack: problems == nil)
            }
        }
        return created
    }

    /// Checks what can be checked before anything is done: the notes are as planned, the sources exist and the
    /// destinations are free.
    private func preflight(_ steps: [LinkChangeStep]) throws {
        for step in steps {
            switch step {
            case .write(let path, let expected, _, _, let locked):
                guard (try? currentText(path, locked: locked)) == expected else {
                    throw LinkRefactorError.planChanged(path)
                }
            case .verify, .members, .depends, .inventory:
                try perform(step)
            case .move(let from, let to):
                guard exists(from) else { throw LinkRefactorError.notFound(from) }
                if VaultPath.folded(from) != VaultPath.folded(to), exists(to) {
                    throw LinkRefactorError.destinationExists(to)
                }
            }
        }
    }

    private func perform(_ step: LinkChangeStep) throws {
        switch step {
        case .write(let path, let expected, let new, let bom, let isLocked):
            guard try currentText(path, locked: isLocked) == expected else { throw LinkRefactorError.planChanged(path) }
            do {
                // The note is checked again at the moment of the replacement, not only before it.
                if isLocked {
                    guard let locked else { throw LinkRefactorError.planChanged(path) }
                    try locked.replace(path, with: new, bom: bom, ifUnchangedFrom: expected)
                } else {
                    try vault.replaceNote((bom ? "\u{FEFF}" : "") + new, at: path, ifUnchangedFrom: expected)
                }
            } catch VaultError.conflict {
                throw LinkRefactorError.planChanged(path)
            }
        case .move(let from, let to):
            try vault.move(from: from, to: to)
        case .members, .depends, .inventory, .verify:
            try check(step)
        }
    }

    /// The steps that only look: the notes and files are what the plan was made from.
    private func check(_ step: LinkChangeStep) throws {
        switch step {
        case .members(let folder, let notes, let withLocked):
            var current = try vault.scan(subtree: folder).notes.map { Keys.path($0.path) }
            if withLocked {
                guard locked != nil else { throw LinkRefactorError.planChanged(folder) }
                current += try lockedNotes(under: folder).map(Keys.path)
            }
            guard current.sorted() == notes.map(Keys.path).sorted() else { throw LinkRefactorError.planChanged(folder) }
        case .inventory(let hash):
            guard (try? currentInventoryHash()) == hash else { throw LinkRefactorError.planChanged("") }
        case .depends(let path, let hash, let isLocked), .verify(let path, let hash, let isLocked):
            guard let text = try? currentText(path, locked: isLocked), noteContentHash(text) == hash else {
                throw LinkRefactorError.planChanged(path)
            }
        case .write, .move:
            break
        }
    }

    /// The text of a note as the steps compare it: a locked note is read by the host, in memory.
    private func currentText(_ path: String, locked isLocked: Bool) throws -> String {
        if isLocked {
            guard let locked else { throw LinkRefactorError.planChanged(path) }
            return try locked.read(path).text
        }
        return try vault.readNote(at: path)
    }

    /// The plain names of the locked notes at or below `folder`, by the files on the disk.
    private func lockedNotes(under folder: String) throws -> [String] {
        try vault.scan(subtree: folder).files.map(\.path).filter {
            LockedOverlay.hasSuffix($0) && Keys.isNote(String($0.dropLast(Vault.lockedSuffix.count)))
        }.map { String($0.dropLast(Vault.lockedSuffix.count)) }
    }

    /// Undoes the steps in the opposite order. Returns a description of what could not be undone, nil when all was.
    private func rollBack(_ done: [LinkChangeStep]) -> String? {
        var problems: [String] = []
        for step in done.reversed() where !step.isCheck {
            do {
                try perform(step.inverse)
            } catch {
                problems.append("\(step.path): \(Self.describe(error))")
            }
        }
        return problems.isEmpty ? nil : problems.joined(separator: "; ")
    }

    /// The folders above a path that do not exist yet, the deepest first.
    private func missingFolders(above path: String) -> [String] {
        var result: [String] = []
        var folder = VaultPath.parent(of: path)
        while !folder.isEmpty, !exists(folder) {
            result.append(folder)
            folder = VaultPath.parent(of: folder)
        }
        return result
    }

    /// Removes folders that are empty (the deepest first); others stay.
    private func removeEmpty(_ folders: [String]) {
        for folder in folders.sorted(by: { VaultPath.components($0).count > VaultPath.components($1).count }) {
            guard let url = try? vault.url(for: folder),
                let contents = try? FileManager.default.contentsOfDirectory(atPath: url.path), contents.isEmpty
            else { continue }
            try? FileManager.default.removeItem(at: url)
        }
    }

    private func exists(_ path: String) -> Bool {
        guard let url = try? vault.url(for: path) else { return false }
        return FileManager.default.fileExists(atPath: url.path)
    }

    static func describe(_ error: Error) -> String {
        if let error = error as? VaultError { return String(describing: error) }
        if let error = error as? LinkRefactorError { return String(describing: error) }
        return error.localizedDescription
    }
}
