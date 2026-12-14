import Foundation
import GRDB
import MarkdownKit
import VaultKit

/// A change of one link in the text of a note.
public struct LinkRewrite: Sendable, Hashable {
    /// 0-based line of the link.
    public var line: Int
    /// The link as it is written now and as it will be (`[[Old]]`, `[[New]]`).
    public var before: String
    public var after: String
    /// UTF-16 range in the text of the note that is replaced, and what it is replaced with.
    public var range: Range<Int>
    public var replacement: String
}

/// The new text of one note: the links that change in it.
public struct PlannedNoteEdit: Sendable, Hashable {
    /// The path of the note before the move (also for a note that moves itself).
    public var path: String
    public var rewrites: [LinkRewrite]
    /// The text read for the plan (without a BOM, line endings as they are) and the text with the rewrites.
    public var originalText: String
    public var newText: String
    /// The file starts with a BOM; it is kept.
    public var hadBOM: Bool
}

/// One move of a file or a folder.
public struct PlannedMove: Sendable, Hashable {
    public enum Kind: String, Sendable, Hashable {
        case note
        case folder
        case attachment
    }

    public enum Reason: String, Sendable, Hashable {
        /// What was asked for.
        case requested
        /// An attachment that only the moved note links to goes with it (docs/05).
        case exclusiveAttachment
    }

    public var from: String
    public var to: String
    public var kind: Kind
    public var reason: Reason
}

/// Something the plan could not do or did not do, which the user should see before the change.
public struct LinkWarning: Sendable, Hashable {
    public enum Kind: String, Sendable, Hashable {
        /// A link cannot be written so that it points to the same file as before.
        case cannotKeepLink
        /// An attachment of the moved note stays where it is.
        case attachmentNotMoved
        /// A note that the index says links to the moved item cannot be read.
        case unreadableNote
    }

    public var kind: Kind
    public var path: String
    public var message: String
}

/// What a rename or a move does, before it is done (a dry run): the moves and the new text of every note that
/// changes. Nothing has been written when a plan exists.
public struct LinkChangePlan: Sendable, Hashable {
    public var moves: [PlannedMove]
    public var edits: [PlannedNoteEdit]
    public var warnings: [LinkWarning]
    /// SHA-256 of the notes that move without being rewritten, as the index knows them: `apply` refuses when one of
    /// them has changed since (the move would carry an edit the plan has not seen).
    public var movedNoteHashes: [String: String] = [:]
    /// The notes found in a moved folder when the plan was made, by folder: `apply` refuses when there are others
    /// by then (they would be carried along with links nobody checked).
    public var movedFolderNotes: [String: [String]] = [:]

    /// Notes whose text changes.
    public var changedNoteCount: Int { edits.count }
    /// Links that change.
    public var rewrittenLinkCount: Int { edits.reduce(0) { $0 + $1.rewrites.count } }
}

public enum LinkRefactorError: Error, Equatable, Sendable {
    /// The item to move is not in the vault.
    case notFound(String)
    /// Something is at the destination already.
    case destinationExists(String)
    /// The destination makes no sense (the same path, a note without `.md`, a file named `.md`, a protected folder).
    case invalidDestination(String)
    /// A folder cannot be moved into itself.
    case movedIntoItself(String)
    /// A note is not what the plan was made from (somebody edited it); make a new plan.
    case planChanged(String)
    /// The new text of a link does not resolve to the target (a bug of the plan, nothing was written).
    case rewriteFailed(path: String, line: Int)
    /// A step failed. `rolledBack` tells whether everything done before it was undone.
    case failed(path: String, message: String, rolledBack: Bool)
}

/// Renaming and moving notes, attachments and folders, with the links to them (and in them) fixed (docs/02,
/// docs/05). The logic is in IndexKit because it needs the resolution of links (`LinkResolver`) and the index to
/// find the notes that link to a file; the files are rewritten through VaultKit, atomically one by one.
///
/// 1. ``planMove(from:to:)`` finds what changes and writes nothing.
/// 2. ``apply(_:)`` does it as one operation: when a step fails, everything before it is undone.
/// 3. ``undo(_:)`` takes the whole operation back with the receipt of ``apply(_:)``.
///
/// The index should be up to date (``VaultIndexer/sync()``) when the plan is made; afterwards the app tells it
/// about the move (``VaultIndexer/recordMove(from:to:)``) and lets it index the edited notes.
public struct LinkRefactor: Sendable {
    public let vault: Vault
    public let index: VaultIndex

    public init(vault: Vault, index: VaultIndex) {
        self.vault = vault
        self.index = index
    }

    /// The plan for renaming a note, an attachment or a folder (`name` is the new last component).
    public func planRename(_ path: String, to name: String) async throws -> LinkChangePlan {
        guard VaultPath.components(name).count == 1 else { throw LinkRefactorError.invalidDestination(name) }
        return try await planMove(from: path, to: VaultPath.join(VaultPath.parent(of: path), name))
    }

    /// The plan for moving (or renaming) a note, an attachment or a folder to `to`, the new path of the item itself.
    public func planMove(from source: String, to destination: String) async throws -> LinkChangePlan {
        let from = VaultPath.components(source).joined(separator: "/")
        let to = VaultPath.components(destination).joined(separator: "/")
        do {
            _ = try vault.url(for: from)
            _ = try vault.url(for: to)
        } catch {
            throw LinkRefactorError.invalidDestination(to)
        }
        let before = try await index.linkSnapshot()
        let kind = try itemKind(from, in: before)
        try validate(from: from, to: to, kind: kind, in: before)

        var moves = [PlannedMove(from: from, to: to, kind: kind, reason: .requested)]
        var warnings: [LinkWarning] = []
        let movedNotes: [String]
        switch kind {
        case .note: movedNotes = [from]
        case .attachment: movedNotes = []
        case .folder: movedNotes = before.notes.map(\.path).filter { VaultPath.isDescendant($0, of: from) }
        }

        // An attachment that only the moved note uses goes with it into `attachments/` of the new folder.
        if kind == .note, Keys.path(VaultPath.parent(of: from)) != Keys.path(VaultPath.parent(of: to)) {
            let relocation = try await exclusiveAttachments(of: from, to: to, in: before)
            moves += relocation.moves
            warnings += relocation.warnings
        }
        let map = PathMap(moves: moves.map { PathMap.Move(from: $0.from, to: $0.to) })
        let after = before.applying(map)

        // Notes that can be affected: the moved ones, and those with a link to a name that is, or becomes, the name
        // of a moved item (links by alias are found through the names of the aliases).
        let names = Self.affectedNames(moves: moves, map: map, in: before)
        var seen = Set(movedNotes.map(Keys.path))
        var sourcePaths = movedNotes
        for path in try await index.notesLinking(toNames: names) where seen.insert(Keys.path(path)).inserted {
            sourcePaths.append(path)
        }
        sourcePaths.sort { Keys.path($0) < Keys.path($1) }

        let edits = try planEdits(of: sourcePaths, map: map, before: before, after: after, warnings: &warnings)
        let rewritten = Set(edits.map { Keys.path($0.path) })
        let unedited = movedNotes.filter { !rewritten.contains(Keys.path($0)) }
        let hashes = try await index.noteHashes(of: unedited)
        var plan = LinkChangePlan(moves: moves, edits: edits, warnings: warnings, movedNoteHashes: hashes)
        if kind == .folder { plan.movedFolderNotes[from] = try diskNotes(of: from, matching: movedNotes) }
        return plan
    }

    /// The notes that are in the folder on the disk. They must be those the index knows (the plan is made from the
    /// index): a note that is not indexed yet would be moved with its links unchecked.
    private func diskNotes(of folder: String, matching indexed: [String]) throws -> [String] {
        let onDisk = try vault.scan(subtree: folder).notes.map(\.path)
        guard Set(onDisk.map(Keys.path)) == Set(indexed.map(Keys.path)) else {
            throw LinkRefactorError.planChanged(folder)
        }
        return onDisk
    }

    /// The names (as links store them) of everything that moves, before and after, and of the aliases of the notes.
    private static func affectedNames(moves: [PlannedMove], map: PathMap, in snapshot: LinkSnapshot) -> Set<String> {
        var names: Set<String> = []
        for move in moves {
            for note in snapshot.notes where VaultPath.isDescendant(note.path, of: move.from) {
                names.insert(Keys.name(of: note.path))
                names.insert(Keys.name(of: map.apply(note.path)))
                for alias in note.aliases { names.insert(Keys.name(of: alias)) }
            }
            for file in snapshot.files where VaultPath.isDescendant(file, of: move.from) {
                names.insert(Keys.fileName(of: file))
                names.insert(Keys.fileName(of: map.apply(file)))
            }
        }
        return names
    }

    private func planEdits(
        of paths: [String], map: PathMap, before: LinkSnapshot, after: LinkSnapshot, warnings: inout [LinkWarning]
    ) throws -> [PlannedNoteEdit] {
        var edits: [PlannedNoteEdit] = []
        for path in paths {
            do {
                if let edit = try planEdit(path, map: map, before: before, after: after, warnings: &warnings) {
                    edits.append(edit)
                }
            } catch LinkRefactorError.rewriteFailed(let failed, let line) {
                // The text with the new names does not read as it should (something in the note reads the new
                // name differently): leave the note alone and say so.
                warnings.append(
                    LinkWarning(
                        kind: .cannotKeepLink, path: failed,
                        message: "Line \(line + 1): the links in the note cannot be rewritten safely."))
            } catch VaultError.notFound {
                warnings.append(
                    LinkWarning(kind: .unreadableNote, path: path, message: "The note is not in the vault any more."))
            } catch VaultError.notUTF8 {
                warnings.append(LinkWarning(kind: .unreadableNote, path: path, message: "The note is not valid UTF-8."))
            }
        }
        return edits
    }

    // MARK: Validation

    private func itemKind(_ path: String, in snapshot: LinkSnapshot) throws -> PlannedMove.Kind {
        if snapshot.containsNote(at: path) { return .note }
        if snapshot.containsFile(at: path) { return .attachment }
        let hasContent =
            snapshot.notes.contains { VaultPath.isDescendant($0.path, of: path) }
            || snapshot.files.contains { VaultPath.isDescendant($0, of: path) }
        if hasContent { return .folder }
        var isDirectory: ObjCBool = false
        let url = try? vault.url(for: path)
        let isFolder = url.map { FileManager.default.fileExists(atPath: $0.path, isDirectory: &isDirectory) } ?? false
        if isFolder && isDirectory.boolValue { return .folder }
        throw LinkRefactorError.notFound(path)
    }

    private func validate(from: String, to: String, kind: PlannedMove.Kind, in snapshot: LinkSnapshot) throws {
        guard Keys.path(from) != Keys.path(to) else { throw LinkRefactorError.invalidDestination(to) }
        switch kind {
        case .note: guard Keys.isNote(to) else { throw LinkRefactorError.invalidDestination(to) }
        case .attachment: guard !Keys.isNote(to) else { throw LinkRefactorError.invalidDestination(to) }
        case .folder: break
        }
        if VaultPath.isDescendant(to, of: from) { throw LinkRefactorError.movedIntoItself(to) }
        // An item moved into an ignored place would drop out of the vault, and its links would break.
        if vault.isExcluded(to, isDirectory: kind == .folder) { throw LinkRefactorError.invalidDestination(to) }
        if kind == .folder {
            // The rules may match only what is inside: `Archive/*.md` for the notes of a folder moved to `Archive`.
            let map = PathMap(moves: [PathMap.Move(from: from, to: to)])
            let inside = snapshot.notes.map(\.path) + snapshot.files
            for path in inside where VaultPath.isDescendant(path, of: from) {
                if vault.isExcluded(map.apply(path), isDirectory: false) {
                    throw LinkRefactorError.invalidDestination(to)
                }
            }
        }
        // A change of the letter case only is a rename of the item itself.
        if VaultPath.folded(from) == VaultPath.folded(to) { return }
        let exists =
            snapshot.containsNote(at: to) || snapshot.containsFile(at: to)
            || snapshot.notes.contains { VaultPath.isDescendant($0.path, of: to) }
            || snapshot.files.contains { VaultPath.isDescendant($0, of: to) }
            || snapshot.notes.contains { VaultPath.isDescendant(to, of: $0.path) }
            || snapshot.files.contains { VaultPath.isDescendant(to, of: $0) }
            || ((try? vault.url(for: to)).map { FileManager.default.fileExists(atPath: $0.path) } ?? false)
        if exists { throw LinkRefactorError.destinationExists(to) }
    }

    // MARK: Attachments of a moved note

    private func exclusiveAttachments(
        of note: String, to destination: String, in snapshot: LinkSnapshot
    ) async throws -> (moves: [PlannedMove], warnings: [LinkWarning]) {
        let text = try vault.readNote(at: note)
        var used: [String] = []
        var seen: Set<String> = []
        for link in MarkdownDocument(text).links {
            guard let parsed = ParsedLink(link), !parsed.target.isEmpty else { continue }
            if case .file(let path) = snapshot.resolve(parsed, from: note), seen.insert(Keys.path(path)).inserted {
                used.append(path)
            }
        }
        let folder = VaultPath.join(VaultPath.parent(of: destination), "attachments")
        var moves: [PlannedMove] = []
        var warnings: [LinkWarning] = []
        var taken: Set<String> = []
        for path in used {
            let others = try await index.notesLinking(toAttachment: path).filter { Keys.path($0) != Keys.path(note) }
            guard others.isEmpty else { continue }
            if Keys.path(VaultPath.parent(of: path)) == Keys.path(folder) { continue }
            let target = VaultPath.join(folder, VaultPath.name(of: path))
            if isBlocked(target, in: snapshot) {
                warnings.append(
                    LinkWarning(
                        kind: .attachmentNotMoved, path: path,
                        message: "A file is where the folder of \(target) should be; the attachment stays where it is.")
                )
                continue
            }
            if vault.isExcluded(target, isDirectory: false) {
                warnings.append(
                    LinkWarning(
                        kind: .attachmentNotMoved, path: path,
                        message: "\(target) is in an ignored place; the attachment stays where it is."))
                continue
            }
            let occupied =
                snapshot.containsFile(at: target) || snapshot.containsNote(at: target)
                || !taken.insert(Keys.path(target)).inserted
                || ((try? vault.url(for: target)).map { FileManager.default.fileExists(atPath: $0.path) } ?? false)
            if occupied {
                warnings.append(
                    LinkWarning(
                        kind: .attachmentNotMoved, path: path,
                        message: "\(target) exists already; the attachment stays where it is."))
                continue
            }
            moves.append(PlannedMove(from: path, to: target, kind: .attachment, reason: .exclusiveAttachment))
        }
        return (moves, warnings)
    }

    /// A part of the path above the target is a file (a note, an attachment or something on the disk).
    private func isBlocked(_ target: String, in snapshot: LinkSnapshot) -> Bool {
        var folder = VaultPath.parent(of: target)
        while !folder.isEmpty {
            if snapshot.containsFile(at: folder) || snapshot.containsNote(at: folder) { return true }
            var isDirectory: ObjCBool = false
            let url = try? vault.url(for: folder)
            let present =
                url.map { FileManager.default.fileExists(atPath: $0.path, isDirectory: &isDirectory) } ?? false
            if present && !isDirectory.boolValue { return true }
            folder = VaultPath.parent(of: folder)
        }
        return false
    }

    // MARK: The links of one note

    private func planEdit(
        _ path: String, map: PathMap, before: LinkSnapshot, after: LinkSnapshot, warnings: inout [LinkWarning]
    ) throws -> PlannedNoteEdit? {
        let text = try vault.readNote(at: path)
        let context = LinkEditContext(path: path, map: map, before: before, after: after)
        guard let edit = try Self.editedText(text, in: context, warnings: &warnings) else { return nil }
        let hadBOM = try vault.startsWithBOM(path)
        return PlannedNoteEdit(
            path: path, rewrites: edit.rewrites, originalText: text, newText: edit.newText, hadBOM: hadBOM)
    }

    /// What the links of a note are changed for: the note (at `path` before the move), the moves, and the vault
    /// before and after them. `keepBrokenPaths` also moves a broken link by a path along with its note; a rewrite that
    /// is replayed on a text that may have it already must not. `movedTargetsOnly` changes only the links that pointed
    /// to a moved item before the move: a link to another item that merely has to be spelled differently (its name is
    /// not unique any more) may be one that was fixed already, which is not told from the text alone.
    struct LinkEditContext {
        var path: String
        var map: PathMap
        var before: LinkSnapshot
        var after: LinkSnapshot
        var keepBrokenPaths = true
        var movedTargetsOnly = false
    }

    /// The links of the note `text` that must change so that they keep pointing where they pointed, and the text with
    /// them changed. `nil` when none does.
    static func editedText(
        _ text: String, in context: LinkEditContext, warnings: inout [LinkWarning]
    ) throws -> (rewrites: [LinkRewrite], newText: String)? {
        let (path, map, before, after) = (context.path, context.map, context.before, context.after)
        let document = MarkdownDocument(text)
        let units = Array(text.utf16)
        let newPath = map.apply(path)
        let folderChanged = Keys.path(VaultPath.parent(of: path)) != Keys.path(VaultPath.parent(of: newPath))
        let caseOnly = map.moves.first.map { VaultPath.folded($0.from) == VaultPath.folded($0.to) } ?? false
        var rewrites: [LinkRewrite] = []
        var expectations: [Int: LinkTargetRef] = [:]
        var literals: [Int: String] = [:]

        for (position, link) in document.links.enumerated() {
            guard let parsed = ParsedLink(link), !parsed.target.isEmpty,
                let pathRange = LinkRendering.pathRange(of: link, in: units)
            else { continue }
            let resolved = before.resolve(parsed, from: path)
            let expected: LinkTargetRef
            var literal: String?
            switch resolved {
            case .note, .file:
                expected = resolved.mapped(map)
                if context.movedTargetsOnly && expected == resolved { continue }
                // Links match without regard to the letter case, but when only the case of a name changes the links
                // to it are written in the new case too.
                let spellingChanged = caseOnly && Keys.path(resolved.path ?? "") != Keys.path(expected.path ?? "")
                if after.resolve(parsed, from: newPath) == expected && !spellingChanged { continue }
            case .unresolved:
                // A broken link by a path keeps pointing to the same (missing) place when its note moves.
                guard context.keepBrokenPaths, folderChanged,
                    parsed.kind == .markdown || parsed.kind == .image || LinkTarget.isRelative(parsed),
                    let resolvedPath = LinkTarget.resolvedPath(raw: parsed.target, fromPath: path)
                else { continue }
                literal = map.apply(resolvedPath)
                expected = .unresolved
            case .ambiguous:
                continue
            }
            let targetPath = expected.path ?? literal ?? ""
            let site = LinkRendering.Site(link: link, parsed: parsed, units: units, pathRange: pathRange)
            let spellings = LinkRendering.spellings(at: site, target: targetPath, from: newPath)
            let chosen = spellings.first { spelling in
                if literal != nil { return true }
                // Read the candidate the way the note will be read, so that a name that looks like an extension
                // (`Release.beta`) is not taken for a note.
                guard let candidate = LinkRendering.reparsed(spelling, like: link) else { return false }
                return after.resolve(candidate, from: newPath) == expected
            }
            guard let chosen else {
                warnings.append(
                    LinkWarning(
                        kind: .cannotKeepLink, path: path,
                        message:
                            "Line \(link.location.line + 1): \(Self.text(of: link, in: units)) cannot point to \(targetPath)."
                    ))
                continue
            }
            let current = String(decoding: units[pathRange], as: UTF16.self)
            if chosen.source == current { continue }
            let linkText = Self.text(of: link, in: units)
            let offset = pathRange.lowerBound - link.location.range.lowerBound
            var linkUnits = Array(linkText.utf16)
            linkUnits.replaceSubrange(offset..<(offset + pathRange.count), with: Array(chosen.source.utf16))
            // The line of the destination: a definition may have it on the line after its label.
            let line = document.location(of: pathRange).line
            rewrites.append(
                LinkRewrite(
                    line: line, before: linkText, after: String(decoding: linkUnits, as: UTF16.self),
                    range: pathRange, replacement: chosen.source))
            expectations[position] = expected
            if let literal { literals[position] = literal }
        }
        guard !rewrites.isEmpty else { return nil }

        var newUnits = units
        for rewrite in rewrites.sorted(by: { $0.range.lowerBound > $1.range.lowerBound }) {
            newUnits.replaceSubrange(rewrite.range, with: Array(rewrite.replacement.utf16))
        }
        let newText = String(decoding: newUnits, as: UTF16.self)
        let context = VerificationContext(path: path, newPath: newPath, original: document, after: after)
        try verify(newText, expectations: expectations, literals: literals, in: context)
        return (rewrites, newText)
    }

    private static func text(of link: Link, in units: [UInt16]) -> String {
        String(decoding: units[link.location.range], as: UTF16.self)
    }

    /// What the new text of a note is checked against.
    private struct VerificationContext {
        var path: String
        var newPath: String
        var original: MarkdownDocument
        var after: LinkSnapshot
    }

    /// Reads the new text again: it has the same links, and those that were rewritten point where they should.
    private static func verify(
        _ text: String, expectations: [Int: LinkTargetRef], literals: [Int: String], in context: VerificationContext
    ) throws {
        let (path, newPath) = (context.path, context.newPath)
        let document = MarkdownDocument(text)
        guard document.links.count == context.original.links.count else {
            throw LinkRefactorError.rewriteFailed(path: path, line: 0)
        }
        for (position, expected) in expectations {
            let line = context.original.links[position].location.line
            guard let parsed = ParsedLink(document.links[position]) else {
                throw LinkRefactorError.rewriteFailed(path: path, line: line)
            }
            let valid: Bool
            if let literal = literals[position] {
                valid =
                    LinkTarget.resolvedPath(raw: parsed.target, fromPath: newPath).map {
                        Keys.path($0) == Keys.path(literal)
                    } ?? false
            } else {
                valid = context.after.resolve(parsed, from: newPath) == expected
            }
            if !valid { throw LinkRefactorError.rewriteFailed(path: path, line: line) }
        }
    }
}

// MARK: Index queries for the plan

extension VaultIndex {
    /// The notes and files of the vault as the links see them.
    func linkSnapshot() async throws -> LinkSnapshot {
        try await read { db in
            var aliases: [String: [String]] = [:]
            let aliasRows = try Row.fetchAll(
                db, sql: "SELECT n.path_key, a.alias FROM aliases a JOIN notes n ON n.id = a.note_id")
            for row in aliasRows { aliases[row["path_key"], default: []].append(row["alias"]) }
            let notes = try Row.fetchAll(db, sql: "SELECT path, path_key FROM notes ORDER BY path_key").map {
                LinkSnapshot.Note(path: $0["path"], aliases: aliases[$0["path_key"] as String] ?? [])
            }
            let files = try String.fetchAll(db, sql: "SELECT path FROM attachments ORDER BY path_key")
            return LinkSnapshot(notes: notes, files: files)
        }
    }

    /// Paths of the notes with a link whose last path component (folded, without `.md`) is one of `names`.
    func notesLinking(toNames names: Set<String>) async throws -> [String] {
        let all = Array(names)
        return try await read { db in
            var result: [String] = []
            for start in stride(from: 0, to: all.count, by: 500) {
                let chunk = Array(all[start..<min(start + 500, all.count)])
                let marks = Array(repeating: "?", count: chunk.count).joined(separator: ",")
                result += try String.fetchAll(
                    db,
                    sql: """
                        SELECT DISTINCT n.path FROM links l JOIN notes n ON n.id = l.from_note
                        WHERE l.name_key IN (\(marks))
                        """, arguments: StatementArguments(chunk))
            }
            return result
        }
    }

    /// The stored hash of each note, by path.
    func noteHashes(of paths: [String]) async throws -> [String: String] {
        try await read { db in
            var result: [String: String] = [:]
            for path in paths {
                let hash = try String.fetchOne(
                    db, sql: "SELECT hash FROM notes WHERE path_key = ?", arguments: [Keys.path(path)])
                if let hash { result[path] = hash }
            }
            return result
        }
    }

    /// Paths of the notes whose links resolve to the attachment.
    func notesLinking(toAttachment path: String) async throws -> [String] {
        try await read { db in
            try String.fetchAll(
                db,
                sql: """
                    SELECT DISTINCT n.path FROM links l JOIN notes n ON n.id = l.from_note
                    WHERE l.target_attachment = ?
                    """, arguments: [path])
        }
    }
}

extension Vault {
    /// Whether the file starts with a UTF-8 BOM, which ``readNote(at:)`` drops.
    func startsWithBOM(_ path: String) throws -> Bool {
        let url = try url(for: path)
        guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        let head = (try? handle.read(upToCount: 3)) ?? Data()
        return Array(head) == [0xEF, 0xBB, 0xBF]
    }
}
