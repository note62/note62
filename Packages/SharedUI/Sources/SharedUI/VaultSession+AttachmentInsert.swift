import EditorKit
import Foundation
import LockKit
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
        // A closed vault keeps its last note: nothing is written into it any more.
        guard !sources.isEmpty, !isStopped else { return false }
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

    /// Inserts a photo or a scan made for the note `path`. Unlike a file of the library or of Files it exists nowhere
    /// else: when that note was closed meanwhile, it is saved as quick capture saves it, into a new note `title` of
    /// the Inbox (``capturedElsewhere``). A note that was protected meanwhile still takes nothing, not even as a
    /// plain copy elsewhere. (Provisional, #1130: the owner decides what happens to a capture of a closed note.)
    public func insertCapture(
        _ data: Data, fileExtension: String, into path: String, title: String
    ) async {
        await insertCapture(.image(data, fileExtension: fileExtension), into: path, title: title)
    }

    /// ``insertCapture(_:fileExtension:into:title:)`` for any source; says whether it was stored.
    @discardableResult
    func insertCapture(_ source: AttachmentSource, into path: String, title: String) async -> Bool {
        guard !isStopped else { return false }
        guard openNote?.path != path else { return insertAttachments([source], into: path) }
        guard !takesNoAttachments(path), root.item(at: path + "." + LockedFile.pathExtension) == nil else {
            reportProtectedAttachment()
            return false
        }
        do {
            capturedElsewhere = try await captureSources([source], title: title).path
            return true
        } catch {
            let message =
                switch error as? QuickCaptureError {
                case .locked:
                    String(localized: "The Inbox folder is protected, so nothing is written to it from here.")
                case .failed(let message) where !message.isEmpty: message
                default: String(localized: "The capture could not be written to the vault.")
                }
            attachmentFailure = AttachmentFailure(name: nil, message: message)
            return false
        }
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
    func takesNoAttachments(_ path: String) -> Bool {
        refreshLockedFolders()
        return isLockedPath(path) || isInLockedFolder(VaultPath.parent(of: path))
    }

    func reportProtectedAttachment() {
        attachmentFailure = AttachmentFailure(
            name: nil, message: String(localized: "A protected note takes no attachments."))
    }
}
