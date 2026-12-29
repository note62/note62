import Foundation
import VaultKit

/// What opening an attachment of a note comes to (docs/05): a file for the system to preview, or the reason there
/// is none. The rules are here so they are tested; the app only shows the result (Quick Look on the phone).
public enum AttachmentOpening: Equatable, Sendable {
    /// The file to show.
    case file(URL)
    /// The vault has no such attachment (a link to a file that was moved or deleted).
    case missing
    /// The path is an encrypted (locked) note; it is not handed to the system in this form.
    case locked
    /// A protected attachment (`photo.jpg.n62lock`, docs/16) at this vault path: the system would get the encrypted
    /// bytes, so the app shows it from memory (``VaultSession/protectedAttachmentContent(at:)``).
    case protected(String)
}

extension VaultSession {
    /// What to do when the user opens the attachment at `path`: a note, a missing path or a locked file is never
    /// handed to the system.
    public func attachmentOpening(for path: String) -> AttachmentOpening {
        guard let item = root.item(at: path) else { return .missing }
        // An encrypted source file is an attachment: it is shown from memory like any other protected one.
        if item.isAttachment, item.isProtectedAttachment { return .protected(item.id) }
        guard !item.isLocked, !isLockedPath(item.id) else { return .locked }
        guard item.isAttachment else { return .missing }
        guard let url = try? vault.url(for: item.id), FileManager.default.fileExists(atPath: url.path) else {
            return .missing
        }
        return .file(url)
    }
}
