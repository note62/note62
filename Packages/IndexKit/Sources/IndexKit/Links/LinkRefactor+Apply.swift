import Foundation
import VaultKit

/// What ``LinkRefactor/apply(_:)`` did, enough to take it back with ``LinkRefactor/undo(_:)``.
public struct LinkChangeReceipt: Sendable, Hashable {
    /// The moves in the order they were done.
    public var moves: [PlannedMove]
    /// Paths of the notes whose text changed, as they are after the moves.
    public var editedPaths: [String]
    /// The notes whose text changed, at their paths before and after the moves.
    public var editedNotes: [EditedNote]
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
    case write(path: String, expected: String, new: String, bom: Bool)
    case move(from: String, to: String)
    /// Checks that a note that is only moved is the one the index knew (SHA-256 of its bytes). Does nothing else.
    case verify(path: String, hash: String)
    /// Checks that the notes in a folder are the ones the plan was made for (a note that appeared since would be
    /// carried along with its links unchecked).
    case members(folder: String, notes: [String])

    var isCheck: Bool {
        switch self {
        case .verify, .members: return true
        case .write, .move: return false
        }
    }

    var inverse: LinkChangeStep {
        switch self {
        case .write(let path, let expected, let new, let bom):
            return .write(path: path, expected: new, new: expected, bom: bom)
        case .move(let from, let to): return .move(from: to, to: from)
        case .verify, .members: return self
        }
    }

    var path: String {
        switch self {
        case .write(let path, _, _, _): return path
        case .move(let from, _): return from
        case .verify(let path, _): return path
        case .members(let folder, _): return folder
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
            .members(folder: $0.key, notes: $0.value)
        }
        steps += plan.movedNoteHashes.sorted { $0.key < $1.key }.map {
            .verify(path: $0.key, hash: $0.value)
        }
        steps += plan.edits.map {
            .write(path: $0.path, expected: $0.originalText, new: $0.newText, bom: $0.hadBOM)
        }
        steps += plan.moves.map { .move(from: $0.from, to: $0.to) }
        let created = try run(steps)
        let map = PathMap(moves: plan.moves.map { PathMap.Move(from: $0.from, to: $0.to) })
        return LinkChangeReceipt(
            moves: plan.moves, editedPaths: plan.edits.map { map.apply($0.path) },
            editedNotes: plan.edits.map {
                EditedNote(before: $0.path, after: map.apply($0.path), contentHash: noteContentHash($0.newText))
            },
            createdFolders: created,
            steps: steps)
    }

    /// Takes back what ``apply(_:)`` did: the notes get their old text and the files move back. It refuses when a
    /// note has been edited since, so that nothing newer is lost. Returns the receipt of the undoing, which the app
    /// passes to the indexer like the one of ``apply(_:)`` (the tasks in the notes keep their ids).
    @discardableResult
    public func undo(_ receipt: LinkChangeReceipt) throws -> LinkChangeReceipt {
        let map = PathMap(moves: receipt.moves.map { PathMap.Move(from: $0.from, to: $0.to) })
        var inverse: [LinkChangeStep] = []
        // A note that only moved must be what it was: an edit since then could not be adjusted to the move back.
        for case .verify(let path, let hash) in receipt.steps {
            inverse.append(.verify(path: map.apply(path), hash: hash))
        }
        // The notes are restored first, at the places they are now, then the files move back.
        for case .write(let path, let expected, let new, let bom) in receipt.steps {
            inverse.append(.write(path: map.apply(path), expected: new, new: expected, bom: bom))
        }
        for case .move(let from, let to) in receipt.steps.reversed() {
            inverse.append(.move(from: to, to: from))
        }
        _ = try run(inverse)
        removeEmpty(receipt.createdFolders)
        var originals: [String: String] = [:]
        for case .write(let path, let expected, _, _) in receipt.steps { originals[Keys.path(path)] = expected }
        let edited = receipt.editedNotes.map {
            EditedNote(
                before: $0.after, after: $0.before, contentHash: noteContentHash(originals[Keys.path($0.before)] ?? ""))
        }
        let moves = receipt.moves.reversed().map {
            PlannedMove(from: $0.to, to: $0.from, kind: $0.kind, reason: $0.reason)
        }
        return LinkChangeReceipt(
            moves: moves, editedPaths: edited.map(\.after), editedNotes: edited, createdFolders: [], steps: inverse)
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
            case .write(let path, let expected, _, _):
                guard (try? vault.readNote(at: path)) == expected else { throw LinkRefactorError.planChanged(path) }
            case .verify, .members:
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
        case .write(let path, let expected, let new, let bom):
            guard try vault.readNote(at: path) == expected else { throw LinkRefactorError.planChanged(path) }
            do {
                // The note is checked again at the moment of the replacement, not only before it.
                try vault.replaceNote((bom ? "\u{FEFF}" : "") + new, at: path, ifUnchangedFrom: expected)
            } catch VaultError.conflict {
                throw LinkRefactorError.planChanged(path)
            }
        case .move(let from, let to):
            try vault.move(from: from, to: to)
        case .members(let folder, let notes):
            let current = try vault.scan(subtree: folder).notes.map { Keys.path($0.path) }.sorted()
            guard current == notes.map(Keys.path).sorted() else { throw LinkRefactorError.planChanged(folder) }
        case .verify(let path, let hash):
            guard let text = try? vault.readNote(at: path), noteContentHash(text) == hash else {
                throw LinkRefactorError.planChanged(path)
            }
        }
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

    private static func describe(_ error: Error) -> String {
        if let error = error as? VaultError { return String(describing: error) }
        if let error = error as? LinkRefactorError { return String(describing: error) }
        return error.localizedDescription
    }
}
