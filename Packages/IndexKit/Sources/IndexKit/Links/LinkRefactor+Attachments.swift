import Foundation
import MarkdownKit
import VaultKit

// The attachments that go with a moved note (docs/05).

extension LinkRefactor {
    static func exists(_ path: String, in vault: Vault) -> Bool {
        (try? vault.url(for: path)).map { FileManager.default.fileExists(atPath: $0.path) } ?? false
    }

    // MARK: Attachments of a moved note

    /// The files that stay where they are because a diagram includes them (the include is relative to the note that
    /// has it and is not rewritten), and the warning for the moved note when it includes a file itself. `nil` when
    /// that cannot be told (a note cannot be read, the host cannot decide): nothing goes along then.
    func includeConstraints(
        of note: String, text: String, in snapshot: LinkSnapshot, overlay: LockedOverlay
    ) -> (Set<String>, [LinkWarning])? {
        guard let included = includedByAnyone(in: snapshot, overlay: overlay) else { return nil }
        guard let own = try? includedFiles(by: text, of: note, in: snapshot, overlay: overlay) else { return nil }
        var warnings: [LinkWarning] = []
        if let first = own.first {
            warnings.append(
                LinkWarning(
                    kind: .cannotKeepLink, path: note,
                    message: "A diagram includes \(first): after the move the include may not find the file."))
        }
        return (included, warnings)
    }

    func exclusiveAttachments(
        of note: String, to destination: String, in snapshot: LinkSnapshot, keepingInPlace: Set<String>,
        overlay: LockedOverlay?
    ) async throws -> (moves: [PlannedMove], warnings: [LinkWarning]) {
        let text = try readText(note, overlay: overlay).text
        // A folder that cannot be read may hold a note that uses the attachment: nothing goes along (the Trash does
        // the same, with the inventory of the vault).
        guard vaultIsReadable(overlay: overlay) else {
            return (
                [],
                [LinkWarning(kind: .attachmentNotMoved, path: note, message: "Part of the vault could not be read.")]
            )
        }
        // The links in locked notes are not in the index: what they use is read from the notes.
        let lockedUsers = try lockedFileUsers(in: snapshot, overlay: overlay)
        var used: [String] = []
        var seen: Set<String> = []
        // What diagrams include with `!include` is not in the links: such a file stays where it is.
        var warnings: [LinkWarning] = []
        var included: Set<String> = []
        if let overlay {
            guard let found = includeConstraints(of: note, text: text, in: snapshot, overlay: overlay) else {
                return (
                    [],
                    [
                        LinkWarning(
                            kind: .attachmentNotMoved, path: note, message: "Which files diagrams include is not known."
                        )
                    ]
                )
            }
            (included, warnings) = found
        }
        for path in linkedFiles(by: text, of: note, in: snapshot) where seen.insert(Keys.path(path)).inserted {
            used.append(path)
        }
        // A locked note that cannot be read may link to any of them: none is taken for used by this note alone.
        if overlay != nil, lockedUsers == nil {
            let warnings = used.map {
                LinkWarning(
                    kind: .attachmentNotMoved, path: $0,
                    message: "A locked note cannot be read, so it is not known who uses the attachment.")
            }
            return ([], warnings)
        }
        let folder = VaultPath.join(VaultPath.parent(of: destination), "attachments")
        var moves: [PlannedMove] = []
        var taken: Set<String> = []
        for path in used {
            if keepingInPlace.contains(where: { VaultPath.isDescendant(path, of: $0) }) { continue }
            if included.contains(Keys.path(path)) {
                warnings.append(
                    LinkWarning(
                        kind: .attachmentNotMoved, path: path,
                        message: "A diagram includes the file with !include; it stays where it is."))
                continue
            }
            let users = try await otherUsers(of: path, besides: note, lockedUsers: lockedUsers, overlay: overlay)
            guard !users else { continue }
            if Keys.path(VaultPath.parent(of: path)) == Keys.path(folder) { continue }
            let target = VaultPath.join(folder, VaultPath.name(of: path))
            let alreadyTaken = !taken.insert(Keys.path(target)).inserted
            if let reason = targetRefusal(target, for: path, in: snapshot, overlay: overlay, taken: alreadyTaken) {
                warnings.append(LinkWarning(kind: .attachmentNotMoved, path: path, message: reason))
                continue
            }
            moves.append(PlannedMove(from: path, to: target, kind: .attachment, reason: .exclusiveAttachment))
        }
        return (moves, warnings)
    }

    /// Whether a note other than `note` uses the attachment (the index knows the links of readable notes; protected
    /// attachments are known there only by their name, and the links of locked notes were read in memory).
    func otherUsers(
        of path: String, besides note: String, lockedUsers: [String: [String]]?, overlay: LockedOverlay?
    ) async throws -> Bool {
        var others = try await index.notesLinking(toAttachment: path).filter { Keys.path($0) != Keys.path(note) }
        if overlay?.isStoredLocked(path) == true {
            others += try await index.notesLinking(toNames: [Keys.fileName(of: path)]).filter {
                Keys.path($0) != Keys.path(note)
            }
        }
        others += (lockedUsers?[Keys.path(path)] ?? []).filter { $0 != Keys.path(note) }
        return !others.isEmpty
    }

    /// Why the attachment cannot go to `target` (it stays where it is), or `nil`.
    func targetRefusal(
        _ target: String, for path: String, in snapshot: LinkSnapshot, overlay: LockedOverlay?, taken: Bool
    ) -> String? {
        if isBlocked(target, in: snapshot) {
            return "A file is where the folder of \(target) should be; the attachment stays where it is."
        }
        let storedTarget = overlay?.isStoredLocked(path) == true ? LockedOverlay.stored(target) : target
        if vault.isExcluded(storedTarget, isDirectory: false) {
            return "\(target) is in an ignored place; the attachment stays where it is."
        }
        let occupied =
            snapshot.containsFile(at: target) || snapshot.containsNote(at: target) || taken
            || ((try? vault.url(for: target)).map { FileManager.default.fileExists(atPath: $0.path) } ?? false)
            || (overlay != nil && Self.exists(LockedOverlay.stored(target), in: vault))
        return occupied ? "\(target) exists already; the attachment stays where it is." : nil
    }

    /// A part of the path above the target is a file (a note, an attachment or something on the disk).
    func isBlocked(_ target: String, in snapshot: LinkSnapshot) -> Bool {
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
}
