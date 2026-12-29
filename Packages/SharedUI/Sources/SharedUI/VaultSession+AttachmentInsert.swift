import EditorKit
import Foundation
import IndexKit
import LockKit
import VaultKit

/// Putting something picked, pasted or dropped into the open note when it takes a while to load (iOS, docs/05).
/// The app asks for the note first (``attachmentTarget()``), loads, and then inserts into that note
/// (``insertAttachments(_:into:mode:)``); nothing is stored when the note is not the open one any more.
extension VaultSession {
    /// The path of the note that attachments go to now, or `nil` when there is no note with Markdown text. A
    /// protected note takes them too: they are encrypted before they are written (``storeAttachments(_:forNote:)``).
    public func attachmentTarget() -> String? {
        guard let note = openNote, !note.isPlainText else { return nil }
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
            reportClosedNote()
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
    /// the Inbox (``capturedElsewhere``). (Provisional, #1130: the owner decides what happens to a capture of a
    /// closed note.) For a protected note see ``keepCapture(_:ofProtected:)``. When it cannot be written at all, it is
    /// kept in `drafts` and stored later.
    public func insertCapture(
        _ data: Data, fileExtension: String, into path: String, title: String, keptIn drafts: CaptureDrafts? = nil
    ) async {
        let source = AttachmentSource.image(data, fileExtension: fileExtension)
        guard await !insertCapture(source, into: path, title: title) else { return }
        guard let drafts, drafts.keep(source, for: self, note: path) else { return }
        attachmentFailure = AttachmentFailure(name: nil, message: Self.captureKeptMessage)
    }

    /// ``insertCapture(_:fileExtension:into:title:)`` for any source; says whether it was stored.
    @discardableResult
    func insertCapture(_ source: AttachmentSource, into path: String, title: String) async -> Bool {
        guard !isStopped else { return false }
        guard openNote?.path != path else { return insertAttachments([source], into: path) }
        guard !isProtectedNote(path), root.item(at: path + "." + LockedFile.pathExtension) == nil else {
            return keepCapture(source, ofProtected: path, title: title)
        }
        do {
            capturedElsewhere = try await captureToInbox(source, title: title)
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

    /// A photo, a scan or a drawing whose protected note was locked or closed before it was ready (#1393). It is
    /// stored encrypted, a new protected note that links it is made next to the original one, and the app says where
    /// (``capturedElsewhere``). The public key is enough and nothing readable is written.
    private func keepCapture(_ source: AttachmentSource, ofProtected path: String, title: String) -> Bool {
        // A note protected while the capture was made has the suffix by now, which makes the attachment encrypted.
        let original = isProtectedNote(path) ? path : path + "." + LockedFile.pathExtension
        guard let attachment = storeAttachments([source], forNote: original).first,
            let note = makeProtectedNote(linking: attachment, beside: original, title: title)
        else { return false }
        capturedElsewhere = note
        return true
    }

    /// A new protected note with the link of `attachment`, next to the note `original` (a folder when it ends with
    /// `/`). The public key is enough. `nil` (said in ``attachmentFailure``) when it cannot be made.
    func makeProtectedNote(linking attachment: String, beside original: String, title: String) -> String? {
        let isFolder = original.hasSuffix("/")
        let folder = isFolder ? String(original.dropLast()) : VaultPath.parent(of: original)
        let stem = isFolder ? title : LockedNoteName.stem(VaultPath.name(of: original)) + " – " + title
        // `url(for:)` takes no empty path: the top of the vault is its root.
        let directory = folder.isEmpty ? vault.rootURL : try? vault.url(for: folder)
        let there = directory.flatMap { try? FileManager.default.contentsOfDirectory(atPath: $0.path) }
        let name = Self.freeNoteName(stem: stem, taken: there ?? [])
        let note = VaultPath.join(folder, name) + "." + LockedFile.pathExtension
        let link = AttachmentLink.text(for: attachment, from: note, style: attachmentLinkStyle)
        do {
            locks.refresh()
            let plain = Data(StableNoteID.newNote(link + "\n").utf8)
            try vault.createFile(try LockedFile.encrypt(plain, to: try locks.publicKey()), at: note)
        } catch {
            attachmentFailure = AttachmentFailure(
                name: VaultPath.name(of: attachment),
                message: String(localized: "The file was stored, but the note that should link it could not be made."))
            return nil
        }
        addToTree(note)
        return note
    }

    /// The same decision for the unfinished drawing (or the kept scan) of a protected place that was left on the
    /// device, where it is already encrypted: its bytes become the attachment of a new protected note. `nil` when it
    /// could not be stored; the draft then stays.
    func noteForKeptDrawing(ofProtected draft: URL, beside original: String, title: String) -> String? {
        guard let sealed = try? Data(contentsOf: draft), (try? LockedFile.keyID(of: sealed)) != nil else { return nil }
        // `<uuid>.<extension>.n62lock`
        let kind = draft.deletingPathExtension().lastPathComponent.dropFirst(37)
        guard let attachment = storeSealed(sealed, extension: String(kind), name: title, beside: original)
        else { return nil }
        return makeProtectedNote(linking: attachment, beside: original, title: title)
    }

    /// `stem.md`, numbered when a note of that name, readable or protected, is among `taken` in any case.
    nonisolated static func freeNoteName(stem: String, taken: [String]) -> String {
        let folded = Set(taken.map(VaultPath.folded))
        return AttachmentNaming.firstFree(stem: stem, fileExtension: "md") { candidate in
            folded.contains(candidate) || folded.contains(VaultPath.folded(candidate + "." + LockedFile.pathExtension))
        }
    }

    /// The editor of a protected note has no attachment provider (the Mac adds nothing to it), so the iPhone and the
    /// iPad connect their picker here. For another note it changes nothing.
    public func connectPickedAttachments(of note: OpenNote, picker: @escaping @MainActor () -> Void) {
        guard isProtectedNote(note.path) else { return }
        note.editor.attachmentPicker = picker
        note.editor.hasAttachmentPicker = { true }
    }

    /// ``canInsertAttachment`` of the iPhone and the iPad, where a protected note takes attachments too.
    public var canPickAttachment: Bool {
        guard let note = openNote, !note.isPlainText else { return false }
        return openAttachmentPath == nil && openView == nil && taskView == nil && externalFile == nil
    }

    private func reportClosedNote() {
        attachmentFailure = AttachmentFailure(
            name: nil,
            message: String(localized: "The note was closed before the file was ready, so nothing was added."))
    }

    /// A file over the limit of a protected attachment, refused before it was read.
    public func reportOversizedAttachment(name: String) {
        attachmentFailure = AttachmentFailure(
            name: name, message: String(localized: "A protected attachment can be at most 50 MB."))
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

    /// A protected note, or a note in a protected folder: nothing readable of its attachments is written, not even
    /// a working copy.
    public func isProtectedNote(_ path: String) -> Bool {
        refreshLockedFolders()
        return isLockedPath(path) || isInLockedFolder(VaultPath.parent(of: path))
    }

    func reportProtectedAttachment() {
        attachmentFailure = AttachmentFailure(
            name: nil, message: String(localized: "A protected note takes no attachments."))
    }
}
