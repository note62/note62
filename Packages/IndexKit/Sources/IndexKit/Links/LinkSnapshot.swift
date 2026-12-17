import Foundation
import VaultKit

/// What a link points to, by the path of the note or file in the snapshot.
enum LinkTargetRef: Equatable {
    case note(String)
    case file(String)
    case unresolved
    case ambiguous

    /// Paths are compared by NFC scalars (the file system may spell a name composed or decomposed).
    static func == (left: LinkTargetRef, right: LinkTargetRef) -> Bool {
        switch (left, right) {
        case (.note(let a), .note(let b)), (.file(let a), .file(let b)): return Keys.path(a) == Keys.path(b)
        case (.unresolved, .unresolved), (.ambiguous, .ambiguous): return true
        default: return false
        }
    }

    var path: String? {
        switch self {
        case .note(let path), .file(let path): return path
        case .unresolved, .ambiguous: return nil
        }
    }

    func mapped(_ map: PathMap) -> LinkTargetRef {
        switch self {
        case .note(let path): return .note(map.apply(path))
        case .file(let path): return .file(map.apply(path))
        default: return self
        }
    }
}

/// Moves of files or folders as a rule for paths: everything at `from` or below it is at `to` (or below it)
/// afterwards.
struct PathMap {
    struct Move {
        var from: String
        var to: String
    }

    var moves: [Move]

    func apply(_ path: String) -> String {
        for move in moves where VaultPath.isDescendant(path, of: move.from) {
            let rest = VaultPath.components(path).dropFirst(VaultPath.components(move.from).count)
            return ([move.to] + rest).joined(separator: "/")
        }
        return path
    }
}

/// The notes (with their aliases) and the other files of a vault in memory: all that resolving a link needs
/// (docs/02, "Rozlišení cíle"). It resolves with the same rules as the index (``LinkResolver``), but without a
/// database, so that the vault can be looked at as it will be after a rename.
struct LinkSnapshot: LinkCandidateSource {
    struct Note: Sendable {
        var path: String
        var aliases: [String]
    }

    let notes: [Note]
    let files: [String]
    private let notesByName: [String: [LinkCandidate]]
    private let notesByAlias: [String: [LinkCandidate]]
    private let filesByName: [String: [LinkCandidate]]

    init(notes: [Note], files: [String]) {
        self.notes = notes
        self.files = files
        var byName: [String: [LinkCandidate]] = [:]
        var byAlias: [String: [LinkCandidate]] = [:]
        for (row, note) in notes.enumerated() {
            let candidate = LinkCandidate(noteRowID: Int64(row), path: note.path, fold: Keys.fold(path: note.path))
            byName[Keys.name(of: note.path), default: []].append(candidate)
            var seen: Set<String> = []
            for alias in note.aliases where seen.insert(VaultPath.folded(alias)).inserted {
                byAlias[VaultPath.folded(alias), default: []].append(candidate)
            }
        }
        var byFile: [String: [LinkCandidate]] = [:]
        for path in files {
            byFile[Keys.fileName(of: path), default: []].append(
                LinkCandidate(noteRowID: nil, path: path, fold: VaultPath.folded(path)))
        }
        notesByName = byName
        notesByAlias = byAlias
        filesByName = byFile
    }

    /// The vault after the paths changed. Notes keep their aliases.
    func applying(_ map: PathMap) -> LinkSnapshot {
        LinkSnapshot(
            notes: notes.map { Note(path: map.apply($0.path), aliases: $0.aliases) }, files: files.map(map.apply))
    }

    /// The vault with its locked items under their plain names: a locked note is a note (without aliases, its front
    /// matter is not read), and a protected attachment is the file the links mean. The stored files
    /// (`Note.md.n62lock`) are not what a link points to.
    func adding(_ overlay: LockedOverlay) -> LinkSnapshot {
        let stored = files.filter { !LockedOverlay.hasSuffix($0) || !overlay.isStoredLocked(overlay.plain($0)) }
        return LinkSnapshot(
            notes: notes + overlay.notes.map { Note(path: $0, aliases: []) }, files: stored + overlay.files)
    }

    func containsNote(at path: String) -> Bool {
        let key = Keys.path(path)
        return notes.contains { Keys.path($0.path) == key }
    }

    func containsFile(at path: String) -> Bool {
        let key = Keys.path(path)
        return files.contains { Keys.path($0) == key }
    }

    /// Where the link written in the note at `path` points.
    func resolve(_ link: ParsedLink, from path: String) -> LinkTargetRef {
        let keys = LinkTarget.keys(link, fromPath: path)
        let row = LinkResolver.LinkRow(
            id: 0, fromNote: -1, fromPath: path, kind: link.kind, toNote: link.pointsToNote, raw: link.target,
            targetKey: keys.target, nameKey: keys.name)
        // Candidates are plain values here, so looking them up cannot fail.
        guard let resolved = try? LinkResolver.resolve(row, from: self) else { return .unresolved }
        if let note = resolved.note, notes.indices.contains(Int(note)) { return .note(notes[Int(note)].path) }
        if let file = resolved.attachment { return .file(file) }
        return resolved.ambiguous ? .ambiguous : .unresolved
    }

    func notes(named key: String) throws -> [LinkCandidate] { notesByName[key] ?? [] }
    func aliases(_ key: String) throws -> [LinkCandidate] { notesByAlias[key] ?? [] }
    func files(named key: String) throws -> [LinkCandidate] { filesByName[key] ?? [] }
}
