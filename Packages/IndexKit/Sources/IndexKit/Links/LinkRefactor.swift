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
    /// The note is locked (docs/16): `path` is its plain name, its text was read in memory and is written encrypted.
    public var isLocked = false
}

/// A text that a decision of a plan stands on: the apply checks that it is still the same.
public struct PlanDependency: Sendable, Hashable {
    /// The plain name for a locked note, the path otherwise.
    public var path: String
    /// SHA-256 of the text as the index hashes notes.
    public var hash: String
    public var locked: Bool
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
    /// The plan was made with locked notes in view (an unlocked session, ``LockedNoteAccess``): the paths in it
    /// that name notes are plain names, and the notes in ``lockedNotes`` are read and written through the same access.
    public var usesLockedNotes = false
    /// Plain names (`Folder/Note.md`) of the locked notes whose hash is checked before they move (``movedNoteHashes``).
    public var lockedNotes: Set<String> = []
    /// The moves by the plain names the links know (``moves`` are the files on the disk).
    var logicalMoves: [PlannedMove] = []

    /// What the decisions about the attachments stand on, other than the notes that are moved or rewritten (those have
    /// their own checks): every note and file read for the use of attachments and for includes, locked ones too.
    /// The apply refuses the plan when one of them is not what it was (a synchronization added a link, an include).
    public var dependencies: [PlanDependency] = []
    /// A fingerprint of the list of files of the vault when the plan decided on the attachments; `nil` when it did not.
    /// A file that came or went since makes the plan stale (it could be a new user of an attachment).
    public var inventoryHash: String?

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
    /// Locked notes read and written in memory, in an unlocked session. Without it they are not looked at: the links
    /// in them are not fixed and the links to them are not known.
    public let locked: (any LockedNoteAccess)?

    public init(vault: Vault, index: VaultIndex, locked: (any LockedNoteAccess)? = nil) {
        self.vault = vault
        self.index = index
        self.locked = locked
    }

    /// The plan for renaming a note, an attachment or a folder (`name` is the new last component).
    public func planRename(_ path: String, to name: String) async throws -> LinkChangePlan {
        guard VaultPath.components(name).count == 1 else { throw LinkRefactorError.invalidDestination(name) }
        return try await planMove(from: path, to: VaultPath.join(VaultPath.parent(of: path), name))
    }

    /// The plan for moving (or renaming) a note, an attachment or a folder to `to`, the new path of the item itself.
    /// `keepingInPlace` are items (and folders) that are moved on their own as well, in the same step: a moved note
    /// does not take along the attachments that are, or lie in, one of them.
    public func planMove(
        from source: String, to destination: String, keepingInPlace: Set<String> = [],
        attachmentsMayMove: Bool = true
    ) async throws -> LinkChangePlan {
        var from = VaultPath.components(source).joined(separator: "/")
        var to = VaultPath.components(destination).joined(separator: "/")
        let overlay = try loadOverlay()
        if let overlay {
            // A locked item is named by its file (`Note.md.n62lock`), the links know it by `Note.md`.
            let plainFrom = overlay.plain(from)
            if plainFrom != from {
                guard LockedOverlay.hasSuffix(to) else { throw LinkRefactorError.invalidDestination(to) }
                from = plainFrom
                to = String(to.dropLast(Vault.lockedSuffix.count))
            }
        }
        do {
            _ = try vault.url(for: from)
            _ = try vault.url(for: to)
        } catch {
            throw LinkRefactorError.invalidDestination(to)
        }
        var before = try await index.linkSnapshot()
        if let overlay { before = before.adding(overlay) }
        let kind = try itemKind(from, in: before)
        try validate(from: from, to: to, kind: kind, in: before, overlay: overlay)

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
            let relocation = try await exclusiveAttachments(
                of: from, to: to, in: before, keepingInPlace: keepingInPlace, overlay: overlay,
                attachmentsMayMove: attachmentsMayMove)
            moves += relocation.moves
            warnings += relocation.warnings
        }
        let map = PathMap(moves: moves.map { PathMap.Move(from: $0.from, to: $0.to) })
        let after = before.applying(map)

        // Notes that can be affected: the moved ones, and those with a link to a name that is, or becomes, the name
        // of a moved item (links by alias are found through the names of the aliases). The index does not know the
        // links in locked notes, so all of them are looked at.
        let names = Self.affectedNames(moves: moves, map: map, in: before)
        var seen = Set(movedNotes.map(Keys.path))
        var sourcePaths = movedNotes
        var candidates = try await index.notesLinking(toNames: names)
        candidates += overlay?.notes ?? []
        for path in candidates where seen.insert(Keys.path(path)).inserted { sourcePaths.append(path) }
        sourcePaths.sort { Keys.path($0) < Keys.path($1) }

        let edits = try planEdits(
            of: sourcePaths, in: PlanView(map: map, before: before, after: after, overlay: overlay),
            warnings: &warnings)
        let rewritten = Set(edits.map { Keys.path($0.path) })
        let unedited = movedNotes.filter { !rewritten.contains(Keys.path($0)) }
        let lockedUnedited = unedited.filter { overlay?.isLockedNote($0) == true }
        var hashes = try await index.noteHashes(of: unedited.filter { overlay?.isLockedNote($0) != true })
        // The hash is of the very read the plan went through (one read of each locked note per plan).
        if let overlay {
            for path in lockedUnedited { hashes[path] = noteContentHash(try readLocked(path, overlay: overlay).text) }
        }
        var plan = LinkChangePlan(
            moves: moves.map { stored($0, overlay: overlay) }, edits: edits, warnings: warnings,
            movedNoteHashes: hashes)
        if let overlay {
            plan.usesLockedNotes = true
            plan.lockedNotes = Set(lockedUnedited.map(Keys.path))
            plan.dependencies = overlay.inputs.dependencies
            plan.inventoryHash = overlay.inputs.usesInventory ? overlay.inventoryHash : nil
            plan.logicalMoves = moves
        }
        if kind == .folder {
            plan.movedFolderNotes[from] = try diskNotes(of: from, matching: movedNotes, overlay: overlay)
        }
        return plan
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

    /// The vault before and after the change, for the notes whose links are planned.
    struct PlanView {
        let map: PathMap
        let before: LinkSnapshot
        let after: LinkSnapshot
        let overlay: LockedOverlay?
    }

    private func planEdits(
        of paths: [String], in view: PlanView, warnings: inout [LinkWarning]
    ) throws -> [PlannedNoteEdit] {
        let overlay = view.overlay
        var edits: [PlannedNoteEdit] = []
        for path in paths {
            do {
                if let edit = try planEdit(path, in: view, warnings: &warnings) {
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
            } catch  where overlay?.isLockedNote(path) == true {
                // A locked note that cannot be read (damaged, or not for this key): its links are not fixed.
                warnings.append(
                    LinkWarning(kind: .unreadableNote, path: path, message: "The locked note cannot be read."))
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

    private func validate(
        from: String, to: String, kind: PlannedMove.Kind, in snapshot: LinkSnapshot, overlay: LockedOverlay? = nil
    ) throws {
        guard Keys.path(from) != Keys.path(to) else { throw LinkRefactorError.invalidDestination(to) }
        switch kind {
        case .note: guard Keys.isNote(to) else { throw LinkRefactorError.invalidDestination(to) }
        case .attachment: guard !Keys.isNote(to) else { throw LinkRefactorError.invalidDestination(to) }
        case .folder: break
        }
        if VaultPath.isDescendant(to, of: from) { throw LinkRefactorError.movedIntoItself(to) }
        // An item moved into an ignored place would drop out of the vault, and its links would break.
        // The rules are checked against the file as it is stored (`Note.md.n62lock`), not the name the links know.
        let storedTo = overlay?.isStoredLocked(from) == true ? LockedOverlay.stored(to) : to
        if vault.isExcluded(storedTo, isDirectory: kind == .folder) { throw LinkRefactorError.invalidDestination(to) }
        if kind == .folder {
            // The rules may match only what is inside: `Archive/*.md` for the notes of a folder moved to `Archive`.
            let map = PathMap(moves: [PathMap.Move(from: from, to: to)])
            let inside = snapshot.notes.map(\.path) + snapshot.files
            for path in inside where VaultPath.isDescendant(path, of: from) {
                let moved = map.apply(path)
                let stored = overlay?.isStoredLocked(path) == true ? LockedOverlay.stored(moved) : moved
                if vault.isExcluded(stored, isDirectory: false) {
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
            || (overlay != nil && Self.exists(LockedOverlay.stored(to), in: vault))
        if exists { throw LinkRefactorError.destinationExists(to) }
    }

    // MARK: The links of one note

    private func planEdit(
        _ path: String, in view: PlanView, warnings: inout [LinkWarning]
    ) throws -> PlannedNoteEdit? {
        let (map, before, after, overlay) = (view.map, view.before, view.after, view.overlay)
        let (text, bom) = try readText(path, overlay: overlay)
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
                // Links match without regard to the letter case, but when only the case of a name changes the links
                // to it are written in the new case too.
                let spellingChanged = caseOnly && Keys.path(resolved.path ?? "") != Keys.path(expected.path ?? "")
                if after.resolve(parsed, from: newPath) == expected && !spellingChanged { continue }
            case .unresolved:
                // A broken link by a path keeps pointing to the same (missing) place when its note moves.
                guard folderChanged, parsed.kind == .markdown || parsed.kind == .image || LinkTarget.isRelative(parsed),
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
        return PlannedNoteEdit(
            path: path, rewrites: rewrites, originalText: text, newText: newText, hadBOM: bom,
            isLocked: overlay?.isLockedNote(path) == true)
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
    private func verify(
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
    public func notesLinking(toAttachment path: String) async throws -> [String] {
        try await read { db in
            try String.fetchAll(
                db,
                sql: """
                    SELECT DISTINCT n.path FROM links l JOIN notes n ON n.id = l.from_note
                    JOIN attachments a ON a.path = l.target_attachment
                    WHERE a.path_key = ?
                    """, arguments: [Keys.path(path)])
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
