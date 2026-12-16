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
        // A folder that cannot be read may hold a note that uses the attachment: nothing goes along (the Trash does
        // the same, with the inventory of the vault).
        guard vaultIsReadable(overlay: overlay) else {
            return ([], [unknownUse(note, "Part of the vault could not be read.")])
        }
        var used: [String] = []
        var warnings: [LinkWarning] = []
        var usage: AttachmentUsage?
        if let overlay {
            // With locked notes in view the host tells the links and includes of every note, readable or locked.
            usage = attachmentUsage(in: snapshot, overlay: overlay)
            guard usage != nil,
                let linked = try? hostLinkedFiles(by: text, of: note, in: snapshot, overlay: overlay),
                let own = try? includedFiles(by: text, of: note, in: snapshot, overlay: overlay)
            else { return ([], [unknownUse(note, "Which files the notes and diagrams use is not known.")]) }
            used = linked
            if let first = own.first {
                warnings.append(
                    LinkWarning(
                        kind: .cannotKeepLink, path: note,
                        message: "A diagram includes \(first): after the move the include may not find the file."))
            }
        } else {
            used = linkedFiles(by: text, of: note, in: snapshot)
        }
        var seen: Set<String> = []
        used = used.filter { seen.insert(Keys.path($0)).inserted }
        let folder = VaultPath.join(VaultPath.parent(of: destination), "attachments")
        var moves: [PlannedMove] = []
        var taken: Set<String> = []
        for path in used {
            if keepingInPlace.contains(where: { VaultPath.isDescendant(path, of: $0) }) { continue }
            if usage?.included.contains(Keys.path(path)) == true {
                warnings.append(
                    LinkWarning(
                        kind: .attachmentNotMoved, path: path,
                        message: "A diagram includes the file with !include; it stays where it is."))
                continue
            }
            let users = try await otherUsers(of: path, besides: note, usage: usage)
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

    private func unknownUse(_ note: String, _ message: String) -> LinkWarning {
        LinkWarning(kind: .attachmentNotMoved, path: note, message: message)
    }

    /// Whether a note other than `note` uses the attachment. With `usage` (locked notes in view) every note was read by
    /// the host; without, the index knows the links of the readable notes.
    func otherUsers(of path: String, besides note: String, usage: AttachmentUsage?) async throws -> Bool {
        if let usage {
            return !(usage.users[Keys.path(path)] ?? []).subtracting([Keys.path(note)]).isEmpty
        }
        return try await !index.notesLinking(toAttachment: path).filter { Keys.path($0) != Keys.path(note) }.isEmpty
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
