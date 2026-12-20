import Foundation
import IndexKit
import LockKit
import VaultKit

/// A note that uses an attachment, as the list of the status bar shows it.
public struct AttachmentUser: Identifiable, Hashable, Sendable {
    public var id: String { path }
    public let path: String
    public let title: String
}

extension VaultSession {
    /// The facts of the attachment at `path`, read off the main thread (the header of the file, never the whole
    /// picture). A protected attachment is encrypted on disk, so only its kind is known.
    public func attachmentFacts(for path: String) async -> AttachmentFacts {
        let name = VaultPath.name(of: path)
        guard let url = try? vault.url(for: path) else {
            return AttachmentFacts.read(at: URL(fileURLWithPath: "/"), fileName: name, readsContent: false)
        }
        let protected = LockedAttachment.isProtected(name)
        return await OffMain.job { AttachmentFacts.read(at: url, fileName: name, readsContent: !protected) }.value
    }

    /// The notes that link to the attachment at `path` (a wikilink, an embed or a Markdown link), once each, by path.
    /// They come from the index, so a locked note and a note of an excluded folder are not among them. Empty until
    /// the index is ready.
    public func notesUsingAttachment(_ path: String) async -> [AttachmentUser] {
        guard let index else { return [] }
        var paths = [path]
        if let plain = LockedAttachment.plainPath(of: path) { paths.append(plain) }
        var found: [String: AttachmentUser] = [:]
        for candidate in paths {
            for note in (try? await index.notesUsing(attachment: candidate)) ?? []
            where !isLockedPath(note.path) {
                found[note.path] = AttachmentUser(path: note.path, title: note.title)
            }
        }
        return found.values.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
    }
}
