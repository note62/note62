import EditorKit
import Foundation
import VaultKit

/// Putting something picked, pasted or dropped into the open note when it takes a while to load (iOS, docs/05).
/// The app asks for the note first (``attachmentTarget()``), loads, and then inserts into that note
/// (``insertAttachments(_:into:mode:)``); nothing is stored when the note is not the open one any more.
extension VaultSession {
    /// The path of the note that attachments go to now, or `nil`: there is no note with Markdown text, or it is
    /// protected, which ``attachmentFailure`` then says.
    public func attachmentTarget() -> String? {
        guard let note = openNote, !note.isPlainText else { return nil }
        guard !takesNoAttachments(note.path) else {
            reportProtectedAttachment()
            return nil
        }
        return note.path
    }

    /// Stores `sources` next to the note `path` and puts their links at the caret of its editor, as one step of
    /// undo. `mode` is the choice for picked files; `nil` writes the links as for a paste. Returns whether anything
    /// was inserted. What fails is in ``attachmentFailure``; the other sources still go in.
    @discardableResult
    public func insertAttachments(
        _ sources: [AttachmentSource], into path: String, mode: AttachmentInsertMode? = nil
    ) -> Bool {
        guard !sources.isEmpty else { return false }
        guard let note = openNote, note.path == path else {
            attachmentFailure = AttachmentFailure(
                name: nil,
                message: String(
                    localized: "The note was closed before the file was ready, so nothing was added."))
            return false
        }
        guard !takesNoAttachments(path) else {
            reportProtectedAttachment()
            return false
        }
        let paths = storeAttachments(sources, forNote: path)
        guard !paths.isEmpty else { return false }
        let links = paths.map { stored in
            if let mode {
                return AttachmentLink.text(for: stored, from: path, style: attachmentLinkStyle, mode: mode)
            }
            return AttachmentLink.text(for: stored, from: path, style: attachmentLinkStyle)
        }
        note.editor.insertAtSelection(links.joined(separator: "\n"))
        return true
    }

    /// A protected note has no attachment provider (as on the Mac), so a paste, a drop or the button of the bar
    /// would do nothing: this says why. For a note that takes attachments it changes nothing.
    public func connectAttachmentRefusal(of note: OpenNote, picker: @escaping @MainActor () -> Void) {
        guard takesNoAttachments(note.path) else { return }
        note.editor.attachmentPicker = picker
        note.editor.hasAttachmentPicker = { false }
        note.editor.attachmentItemHandler = { [weak self] _, _ in self?.reportProtectedAttachment() }
    }

    /// A picked, pasted or dropped thing that could not be loaded.
    public func reportUnreadableAttachment(name: String?) {
        attachmentFailure = AttachmentFailure(name: name, message: String(localized: "The file could not be read."))
    }

    /// The pages of a scan (JPEG or PNG data) as one PDF, named after the note; `nil` when it cannot be made.
    public nonisolated static func scannedAttachment(pages: [Data]) async -> AttachmentSource? {
        let pdf = await OffMain.job { ScanPDF.make(from: pages) }.value
        return pdf.map { .image($0, fileExtension: "pdf") }
    }

    /// A protected note, or a note in a protected folder: plain attachments must not lie next to it.
    private func takesNoAttachments(_ path: String) -> Bool {
        refreshLockedFolders()
        return isLockedPath(path) || isInLockedFolder(VaultPath.parent(of: path))
    }

    private func reportProtectedAttachment() {
        attachmentFailure = AttachmentFailure(
            name: nil, message: String(localized: "A protected note takes no attachments."))
    }
}
