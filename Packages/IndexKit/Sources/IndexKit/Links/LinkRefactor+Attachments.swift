import Foundation
import MarkdownKit
import VaultKit

// The attachments that go with a moved note (docs/05).

extension LinkRefactor {
    static func exists(_ path: String, in vault: Vault) -> Bool {
        (try? vault.url(for: path)).map { FileManager.default.fileExists(atPath: $0.path) } ?? false
    }

    // MARK: Attachments of a moved note

    func exclusiveAttachments(
        of note: String, to destination: String, in snapshot: LinkSnapshot, keepingInPlace: Set<String>,
        overlay: LockedOverlay?
    ) async throws -> (moves: [PlannedMove], warnings: [LinkWarning]) {
        let text = try readText(note, overlay: overlay).text
        // The links in locked notes are not in the index: what they use is read from the notes.
        let lockedUsers = try lockedFileUsers(in: snapshot, overlay: overlay)
        var used: [String] = []
        var seen: Set<String> = []
        // What the diagrams of the note include is not in its links; when the host cannot tell, nothing goes along.
        guard let files = try? filesUsed(by: text, of: note, in: snapshot, overlay: overlay) else {
            return (
                [],
                [LinkWarning(kind: .attachmentNotMoved, path: note, message: "The files the note uses are not known.")]
            )
        }
        for path in files where seen.insert(Keys.path(path)).inserted { used.append(path) }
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
        var warnings: [LinkWarning] = []
        var taken: Set<String> = []
        for path in used {
            if keepingInPlace.contains(where: { VaultPath.isDescendant(path, of: $0) }) { continue }
            var others = try await index.notesLinking(toAttachment: path).filter { Keys.path($0) != Keys.path(note) }
            if overlay?.isStoredLocked(path) == true {
                // The index does not know a protected attachment by its plain name: a note that links to a file of
                // that name may mean it.
                others += try await index.notesLinking(toNames: [Keys.fileName(of: path)]).filter {
                    Keys.path($0) != Keys.path(note)
                }
            }
            others += (lockedUsers?[Keys.path(path)] ?? []).filter { $0 != Keys.path(note) }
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
            let storedTarget = overlay?.isStoredLocked(path) == true ? LockedOverlay.stored(target) : target
            if vault.isExcluded(storedTarget, isDirectory: false) {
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
                || (overlay != nil && Self.exists(LockedOverlay.stored(target), in: vault))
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
