import Foundation
import GRDB
import VaultKit

/// How the target of a link is written down in the `links` table so that it can be resolved (and resolved again
/// when a candidate appears or disappears).
enum LinkTarget {
    /// The path a Markdown link or image points to, relative to the vault root, with `.`/`..` resolved. Nil when
    /// it leaves the vault.
    static func resolvedPath(raw: String, fromPath: String) -> String? {
        var parts: [String] = raw.hasPrefix("/") ? [] : VaultPath.components(VaultPath.parent(of: fromPath))
        for part in VaultPath.components(raw) {
            if part == "." { continue }
            if part == ".." {
                guard !parts.isEmpty else { return nil }
                parts.removeLast()
            } else {
                parts.append(part)
            }
        }
        return parts.isEmpty ? nil : parts.joined(separator: "/")
    }

    /// A wikilink or an embed with `.` or `..` in its path (`[[../B]]`) is relative to the folder of the note, like
    /// a Markdown link; one without them is a path from the root of the vault (docs/02).
    static func isRelative(_ link: ParsedLink) -> Bool {
        guard link.kind == .wikilink || link.kind == .embed else { return false }
        return VaultPath.components(link.target).contains { $0 == "." || $0 == ".." }
    }

    /// `(targetKey, nameKey)` of a link: the folded path or reference and the folded last component. Notes are
    /// compared without `.md`, files with their extension.
    static func keys(_ link: ParsedLink, fromPath: String) -> (target: String, name: String) {
        if link.target.isEmpty { return ("", "") }
        let reference: String
        switch link.kind {
        case .wikilink where !isRelative(link), .embed where !isRelative(link):
            reference = link.target
        case .wikilink, .embed, .markdown, .image:
            // Leaving the vault with `..` is a link to nothing.
            guard let resolved = resolvedPath(raw: link.target, fromPath: fromPath) else { return ("", "") }
            reference = resolved
        }
        if link.pointsToNote { return (Keys.fold(path: reference), Keys.name(of: reference)) }
        return (VaultPath.folded(reference), Keys.fileName(of: reference))
    }
}

/// A note or a file a link may point to.
struct LinkCandidate {
    var noteRowID: Int64?
    var path: String
    /// Folded path (notes without `.md`).
    var fold: String
}

struct ResolvedLink: Equatable {
    var note: Int64?
    var attachment: String?
    var ambiguous = false
}

/// Where the candidates of a link come from: the database while indexing, a ``LinkSnapshot`` in memory when a
/// rename is planned. The rules of docs/02 are the same for both (``LinkResolver/resolve(_:from:)``).
protocol LinkCandidateSource {
    func notes(named key: String) throws -> [LinkCandidate]
    func aliases(_ key: String) throws -> [LinkCandidate]
    func files(named key: String) throws -> [LinkCandidate]
}

/// Resolves links the way docs/02 says: the exact path, then the unique file name, then an alias; among several
/// candidates the nearest one in the folder tree (a tie is ambiguous), an exact match of the letter case first.
/// Candidates are looked up by name and cached, so create one resolver per transaction, after the writes.
final class LinkResolver: LinkCandidateSource {
    private let db: Database
    private var notesByName: [String: [LinkCandidate]] = [:]
    private var notesByAlias: [String: [LinkCandidate]] = [:]
    private var filesByName: [String: [LinkCandidate]] = [:]

    init(db: Database) {
        self.db = db
    }

    struct LinkRow {
        var id: Int64
        var fromNote: Int64
        var fromPath: String
        var kind: IndexedLinkKind
        var toNote: Bool
        var raw: String
        var targetKey: String
        var nameKey: String
    }

    func resolve(_ link: LinkRow) throws -> ResolvedLink {
        try Self.resolve(link, from: self)
    }

    static func resolve(_ link: LinkRow, from source: some LinkCandidateSource) throws -> ResolvedLink {
        if link.raw.isEmpty { return ResolvedLink(note: link.fromNote) }  // `[[#Heading]]`
        guard !link.nameKey.isEmpty else { return ResolvedLink() }
        let explicitPath: String?
        let relative = VaultPath.components(link.raw).contains { $0 == "." || $0 == ".." }
        let isPathMatch: Bool
        switch link.kind {
        case .wikilink where !relative, .embed where !relative:
            explicitPath = link.raw.contains("/") ? link.raw : nil
            isPathMatch = false
        case .wikilink, .embed, .markdown, .image:
            explicitPath = LinkTarget.resolvedPath(raw: link.raw, fromPath: link.fromPath)
            isPathMatch = true
        }
        let fromFolder = VaultPath.components(VaultPath.parent(of: link.fromPath))
        if link.toNote {
            var found = try source.notes(named: link.nameKey)
            found = Self.filterByPath(found, key: link.targetKey, reference: explicitPath, exactOnly: isPathMatch)
            if found.isEmpty, !isPathMatch { found = try source.aliases(link.targetKey) }
            return Self.choose(found, from: fromFolder, reference: explicitPath ?? link.raw, isNote: true)
        }
        var found = try source.files(named: link.nameKey)
        found = Self.filterByPath(found, key: link.targetKey, reference: explicitPath, exactOnly: isPathMatch)
        return Self.choose(found, from: fromFolder, reference: explicitPath ?? link.raw, isNote: false)
    }

    /// With a path in the reference only the candidates at that path (or below a longer one for a wikilink) stay.
    private static func filterByPath(
        _ candidates: [LinkCandidate], key: String, reference: String?, exactOnly: Bool
    ) -> [LinkCandidate] {
        guard reference != nil else { return candidates }
        let exact = candidates.filter { $0.fold == key }
        if exact.isEmpty && !exactOnly { return candidates.filter { $0.fold.hasSuffix("/" + key) } }
        return exact
    }

    private static func choose(
        _ candidates: [LinkCandidate], from folder: [String], reference: String, isNote: Bool
    ) -> ResolvedLink {
        guard !candidates.isEmpty else { return ResolvedLink() }
        var pool = candidates
        // An exact match of the letter case wins over the others.
        let wanted = VaultPath.normalized(isNote ? Keys.stripNoteExtension(reference) : reference)
        let exact = pool.filter {
            let name = VaultPath.normalized(isNote ? Keys.stripNoteExtension($0.path) : $0.path)
            return name == wanted || name.hasSuffix("/" + wanted)
        }
        if !exact.isEmpty { pool = exact }
        let distances = pool.map { distance(from: folder, to: VaultPath.components(VaultPath.parent(of: $0.path))) }
        let best = distances.min() ?? 0
        let nearest = zip(pool, distances).filter { $0.1 == best }.map(\.0)
        guard nearest.count == 1, let target = nearest.first else { return ResolvedLink(ambiguous: true) }
        return ResolvedLink(note: target.noteRowID, attachment: target.noteRowID == nil ? target.path : nil)
    }

    /// Steps up from `from` to the common ancestor plus steps down to `to` (docs/02).
    static func distance(from: [String], to: [String]) -> Int {
        var common = 0
        let scalars: (String) -> [UInt32] = { VaultPath.normalized($0).unicodeScalars.map(\.value) }
        while common < min(from.count, to.count), scalars(from[common]) == scalars(to[common]) { common += 1 }
        return (from.count - common) + (to.count - common)
    }

    // MARK: Candidates

    func notes(named key: String) throws -> [LinkCandidate] {
        if let cached = notesByName[key] { return cached }
        let rows = try Row.fetchAll(
            db.cachedStatement(sql: "SELECT id, path, path_fold FROM notes WHERE name_key = ?"), arguments: [key])
        let result = rows.map { LinkCandidate(noteRowID: $0["id"], path: $0["path"], fold: $0["path_fold"]) }
        notesByName[key] = result
        return result
    }

    func aliases(_ key: String) throws -> [LinkCandidate] {
        if let cached = notesByAlias[key] { return cached }
        let rows = try Row.fetchAll(
            db.cachedStatement(
                sql: """
                    SELECT DISTINCT n.id, n.path, n.path_fold FROM aliases a JOIN notes n ON n.id = a.note_id WHERE a.key = ?
                    """), arguments: [key])
        let result = rows.map { LinkCandidate(noteRowID: $0["id"], path: $0["path"], fold: $0["path_fold"]) }
        notesByAlias[key] = result
        return result
    }

    func files(named key: String) throws -> [LinkCandidate] {
        if let cached = filesByName[key] { return cached }
        let rows = try Row.fetchAll(
            db.cachedStatement(sql: "SELECT path, path_fold FROM attachments WHERE name_key = ?"), arguments: [key])
        let result = rows.map { LinkCandidate(noteRowID: nil, path: $0["path"], fold: $0["path_fold"]) }
        filesByName[key] = result
        return result
    }
}
