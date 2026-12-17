import Foundation
import MarkdownKit
import VaultKit

// The attachments that go with a moved note (docs/05).

extension LinkRefactor {
    static func exists(_ path: String, in vault: Vault) -> Bool {
        (try? vault.url(for: path)).map { FileManager.default.fileExists(atPath: $0.path) } ?? false
    }

    // MARK: Attachments of a moved note

    /// What is known about the links of the moved note, for the rule that decides each of its attachments.
    private struct NoteLinks {
        var used: [String] = []
        var warnings: [LinkWarning] = []
        var usage: AttachmentUsage?
        /// How many times the host finds a link to each file (by `Keys.path`), and how many of them the plan can
        /// rewrite (the line-based model of the note): the plan rewrites only the latter.
        var hostCounts: [String: Int] = [:]
        var rewritableCounts: [String: Int] = [:]
    }

    private func noteLinks(
        of note: String, text: String, in snapshot: LinkSnapshot, overlay: LockedOverlay?
    ) -> NoteLinks? {
        var links = NoteLinks()
        let modelled = linkedFiles(by: text, of: note, in: snapshot)
        for file in modelled { links.rewritableCounts[Keys.path(file), default: 0] += 1 }
        guard let overlay else {
            links.used = modelled
            return links
        }
        // With locked notes in view the host tells the links and includes of every note, readable or locked.
        links.usage = attachmentUsage(in: snapshot, overlay: overlay)
        guard links.usage != nil,
            let linked = try? hostLinkedFiles(by: text, of: note, in: snapshot, overlay: overlay),
            let own = try? includedFiles(by: text, of: note, in: snapshot, overlay: overlay)
        else { return nil }
        links.used = linked
        for file in linked { links.hostCounts[Keys.path(file), default: 0] += 1 }
        if let first = own.first {
            links.warnings.append(
                LinkWarning(
                    kind: .cannotKeepLink, path: note,
                    message: "A diagram includes \(first): after the move the include may not find the file."))
        }
        // A link the plan cannot rewrite (one over several lines) is not corrected when the note moves.
        if linked.count > modelled.count {
            links.warnings.append(
                LinkWarning(
                    kind: .cannotKeepLink, path: note,
                    message: "A link over several lines is not rewritten: it may not find its file after the move."))
        }
        return links
    }

    /// The one rule for every attachment of a moved note: it goes along only when (a) all links to it are known (the
    /// whole vault was read, every note and diagram, saved text included), (b) the plan can rewrite every link to it
    /// in the moved note, and (c) moving it breaks nothing it refers to itself (a file with `!include`). Otherwise it
    /// stays, and this tells why. Who else uses it is decided by the caller.
    private func stayReason(for path: String, links: NoteLinks, overlay: LockedOverlay?) -> String? {
        let key = Keys.path(path)
        if links.usage?.included.contains(key) == true {
            return "A diagram includes the file with !include; it stays where it is."
        }
        if (links.hostCounts[key] ?? 0) > (links.rewritableCounts[key] ?? 0) {
            return "A link to the file cannot be rewritten (it spans lines); the attachment stays where it is."
        }
        if attachmentHoldsIncludes(path, overlay: overlay) {
            return "The file includes other files or cannot be read; it stays where it is."
        }
        return nil
    }

    /// Whether the attachment is a text with an `!include` (the resolver reads any file with a text content, not only
    /// diagram files), or cannot be read to tell: moving it would break what it includes. A file that is no text
    /// (an image) includes nothing.
    private func attachmentHoldsIncludes(_ path: String, overlay: LockedOverlay?) -> Bool {
        let text: String
        if let overlay, overlay.isStoredLocked(path), let locked {
            do { text = try locked.read(path).text } catch VaultError.notUTF8 { return false } catch { return true }
            overlay.inputs.record(path, text: text, locked: true)
        } else {
            do {
                text = try vault.readNote(at: path, maxBytes: Self.includeFileLimit)
            } catch VaultError.notUTF8 {
                return false
            } catch VaultError.fileTooLarge {
                return false
            } catch { return true }
        }
        if let overlay, !overlay.isStoredLocked(path) { overlay.inputs.record(path, text: text, locked: false) }
        return text.contains("!include")
    }

    /// The largest file an `!include` reads (``PlantUMLIncludeResolver/maxFileBytes`` in the preview).
    private static let includeFileLimit = 256 * 1024

    func exclusiveAttachments(
        of note: String, to destination: String, in snapshot: LinkSnapshot, keepingInPlace: Set<String>,
        overlay: LockedOverlay?, attachmentsMayMove: Bool = true
    ) async throws -> (moves: [PlannedMove], warnings: [LinkWarning]) {
        let text = try readText(note, overlay: overlay).text
        guard attachmentsMayMove else {
            return ([], [unknownUse(note, "Something typed is not saved yet, so no attachment goes along.")])
        }
        // A folder that cannot be read may hold a note that uses the attachment: nothing goes along (the Trash does
        // the same, with the inventory of the vault).
        guard vaultIsReadable(overlay: overlay) else {
            return ([], [unknownUse(note, "Part of the vault could not be read.")])
        }
        guard var links = noteLinks(of: note, text: text, in: snapshot, overlay: overlay) else {
            return ([], [unknownUse(note, "Which files the notes and diagrams use is not known.")])
        }
        var seen: Set<String> = []
        let used = links.used.filter { seen.insert(Keys.path($0)).inserted }
        let folder = VaultPath.join(VaultPath.parent(of: destination), "attachments")
        var moves: [PlannedMove] = []
        var taken: Set<String> = []
        for path in used {
            if keepingInPlace.contains(where: { VaultPath.isDescendant(path, of: $0) }) { continue }
            if let reason = stayReason(for: path, links: links, overlay: overlay) {
                links.warnings.append(LinkWarning(kind: .attachmentNotMoved, path: path, message: reason))
                continue
            }
            let users = try await otherUsers(of: path, besides: note, usage: links.usage)
            guard !users else { continue }
            if Keys.path(VaultPath.parent(of: path)) == Keys.path(folder) { continue }
            let target = VaultPath.join(folder, VaultPath.name(of: path))
            let alreadyTaken = !taken.insert(Keys.path(target)).inserted
            if let reason = targetRefusal(target, for: path, in: snapshot, overlay: overlay, taken: alreadyTaken) {
                links.warnings.append(LinkWarning(kind: .attachmentNotMoved, path: path, message: reason))
                continue
            }
            moves.append(PlannedMove(from: path, to: target, kind: .attachment, reason: .exclusiveAttachment))
        }
        return (moves, links.warnings)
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
