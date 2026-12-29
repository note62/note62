import Foundation
import IndexKit
import LockKit
import MarkdownKit
import PreviewKit
import VaultKit

/// A drawing that is open on the canvas: the file it came from, as it was read.
public struct EditableDrawing: Equatable, Sendable {
    public let path: String
    /// The data of the strokes (`PKDrawing`).
    public let drawing: Data
    /// The bytes of the file; it is only replaced while it still has them.
    public let original: Data
    /// The note that showed it, `nil` when there was none that can hold a link.
    public let origin: DrawingOrigin?

    /// Stored encrypted (`….sketch.png.n62lock`): ``original`` are the encrypted bytes, ``drawing`` came from memory.
    var isProtected: Bool { LockedAttachment.isProtected(VaultPath.name(of: path)) }
}

/// The note a drawing was opened from, as it was then. It follows the moves and renames made in the app while the
/// canvas is open.
@MainActor
public final class DrawingOrigin {
    /// Where the note is now.
    private(set) var path: String
    let openedPath: String
    let drawingPath: String
    /// The stable ID, which finds a note that was moved outside the app.
    let noteID: String?
    /// The destinations of its embeds that show the drawing, as written.
    let targets: Set<DrawingLink.Written>
    /// Which of those embeds was tapped, in the order the preview draws them; `nil` when none of them was.
    let occurrence: Int?
    private var stop: (() -> Void)?

    init(
        path: String, drawing: String, noteID: String?, targets: Set<DrawingLink.Written>, occurrence: Int?,
        session: VaultSession
    ) {
        self.path = path
        drawingPath = drawing
        openedPath = path
        self.noteID = noteID
        self.targets = targets
        self.occurrence = occurrence
        stop = session.observeMoves { [weak self] moves in
            guard let self else { return }
            self.path = VaultSession.moved(self.path, by: moves)
        }
    }

    func finish() {
        stop?()
        stop = nil
    }
}

extension DrawingOrigin: Equatable {
    public nonisolated static func == (lhs: DrawingOrigin, rhs: DrawingOrigin) -> Bool { lhs === rhs }
}

/// Where New Drawing of the menu of New Note puts its note, and how the window shows it (docs/05).
public struct NewDrawingPlace {
    /// The folder where New Note would make a note (`""` is the top of the vault).
    public let folder: String
    /// Runs the job that writes the note and shows what it made; says whether it made one.
    public let show: @MainActor (_ make: @MainActor () async -> String?) async -> Bool

    public init(folder: String, show: @escaping @MainActor (_ make: @MainActor () async -> String?) async -> Bool) {
        self.folder = folder
        self.show = show
    }
}

/// What "Done" on the canvas of an existing drawing came to.
public enum DrawingSave: Equatable, Sendable {
    case overwritten
    /// The file changed or disappeared meanwhile: stored as a new file at this path, and linked as `link` says.
    case savedAsNew(String, link: DrawingLinkPlace)
    /// Nothing was written; ``VaultSession/attachmentFailure`` says why.
    case failed
}

/// Where the link of the second version of a drawing went.
public enum DrawingLinkPlace: Equatable, Sendable {
    /// Into the note that shows the first version.
    case note
    /// Into this new note of the Inbox.
    case inbox(String)
    /// Into this new protected note next to the one that shows the first version.
    case protectedNote(String)
    /// Nowhere: the file is only beside the first one.
    case nowhere
}

/// Drawings (docs/05): PNG files with their strokes inside (`DrawingFile`), made and edited on iOS.
extension VaultSession {
    /// The drawing behind the picture `path`, when it can be edited: `nil` for another picture, a damaged file or
    /// one of a newer format. A protected drawing is decrypted in memory, so only while the notes are unlocked. A
    /// readable one that is protected otherwise, or shown in a protected note, is not edited: the new version would
    /// be written unencrypted.
    public func drawingToEdit(at path: String, occurrence: Int? = nil) async -> EditableDrawing? {
        // The preview names a protected drawing by its plain name.
        guard !isStopped, let path = PreviewHost.attachmentPath(path, in: root), let url = try? vault.url(for: path)
        else { return nil }
        let isProtected = LockedAttachment.isProtected(VaultPath.name(of: path))
        let session = isProtected ? session(for: path) : nil
        guard isProtected ? session != nil : !isDrawingProtected(path) else { return nil }
        // Before the file is read: the note that shows the picture now.
        let note = openNote.flatMap { $0.isPlainText ? nil : $0 }
        let read = await Task.detached(priority: .userInitiated) { Self.readDrawing(url, decryptedBy: session) }
            .value
        // The notes may have been locked while the file was read.
        guard let read, !isProtected || self.session(for: path) != nil else { return nil }
        return EditableDrawing(
            path: path, drawing: read.drawing, original: read.file,
            origin: note.map { drawingOrigin(of: path, in: $0, occurrence: occurrence) })
    }

    /// Stores a new drawing and puts its link at the caret of the note `note`, with the rules of a photo of the
    /// camera: it exists nowhere else, so for a note that was closed meanwhile it goes into a new note of the Inbox.
    /// `false` when nothing was stored.
    public func insertDrawing(_ png: Data, into note: String, name: String) async -> Bool {
        await insertCapture(.drawing(png, base: name), into: note, title: name)
    }

    /// Whether a new drawing can go into `folder`; says why when it cannot (a protected folder takes none).
    public func offersNewDrawing(in folder: String) -> Bool {
        refreshLockedFolders()
        guard !isProtectionUnclear(of: folder) else {
            attachmentFailure = AttachmentFailure(name: nil, message: Self.unclearProtectionMessage)
            return false
        }
        guard isInLockedFolder(folder) else { return true }
        reportProtectedDrawingFolder()
        return false
    }

    /// Makes a new note with the drawing `png` in `folder`, where New Note would make one, and opens it. `nil` for
    /// an empty drawing (`png` is `nil`), which makes nothing, and when nothing could be stored;
    /// ``attachmentFailure`` then says why.
    public func createDrawingNote(_ png: Data?, in folder: String, title: String) async -> String? {
        guard let png, !isStopped, offersNewDrawing(in: folder) else { return nil }
        do {
            let note = try await captureSources([.drawing(png, base: title)], title: title, folder: folder)
            openCreated(note.path)
            return note.path
        } catch QuickCaptureError.locked {
            reportProtectedDrawingFolder()
        } catch {
            let message =
                switch error as? QuickCaptureError {
                case .failed(let message) where !message.isEmpty: message
                default: String(localized: "The capture could not be written to the vault.")
                }
            attachmentFailure = AttachmentFailure(name: nil, message: message)
        }
        return nil
    }

    private func reportProtectedDrawingFolder() {
        attachmentFailure = AttachmentFailure(
            name: nil, message: String(localized: "A protected folder takes no drawings."))
    }

    /// Writes a new version of `drawing` over its file, atomically and only while the file is the one that was
    /// opened; otherwise the new version is kept as a new file and linked beside the first one, in the note
    /// `title` of the Inbox when the note that showed it cannot take the link.
    public func saveDrawing(_ png: Data, over drawing: EditableDrawing, title: String) async -> DrawingSave {
        guard !isStopped else { return .failed }
        var content = png
        var key: LockPublicKey?
        if drawing.isProtected {
            // The public key is enough: the notes may have been locked while the canvas was open.
            guard let sealed = encryptedDrawing(png, of: drawing.path) else { return .failed }
            (content, key) = sealed
        } else if isProtectedNow(drawing.origin) {
            return await keepEncryptedCopy(png, of: drawing, title: title)
        } else if isDrawingProtected(drawing.path) {
            reportProtectedAttachment()
            return .failed
        }
        do {
            try vault.replaceFile(content, at: drawing.path, ifBytesUnchangedFrom: drawing.original)
            drawingOverwritten?()
            drawing.origin?.finish()
            return .overwritten
        } catch VaultError.conflict, VaultError.notFound {
            let plain = LockedAttachment.plainPath(of: drawing.path) ?? drawing.path
            guard let copy = storeDrawingCopy(png, of: plain, encryptWith: key) else { return .failed }
            let place = await link(copy, from: drawing.origin, title: title, encrypted: key != nil)
            drawing.origin?.finish()
            return .savedAsNew(copy, link: place)
        } catch {
            attachmentFailure = AttachmentFailure(
                name: VaultPath.name(of: drawing.path), message: (error as NSError).localizedDescription)
            return .failed
        }
    }

    /// The note of a readable drawing was protected while it was edited: the new version is stored encrypted beside
    /// the first one, never over it, and linked from a protected place.
    private func keepEncryptedCopy(_ png: Data, of drawing: EditableDrawing, title: String) async -> DrawingSave {
        guard let (_, key) = encryptedDrawing(png, of: drawing.path),
            let copy = storeDrawingCopy(png, of: drawing.path, encryptWith: key)
        else { return .failed }
        let place = await link(copy, from: drawing.origin, title: title, encrypted: true)
        drawing.origin?.finish()
        return .savedAsNew(copy, link: place)
    }

    /// The new version of a protected drawing, encrypted, and the key; `nil` (said in ``attachmentFailure``) when
    /// it is over the limit or the keys cannot be read.
    private func encryptedDrawing(_ png: Data, of path: String) -> (Data, LockPublicKey)? {
        let name = LockedAttachment.plainName(of: VaultPath.name(of: path))
        let message: String
        locks.refresh()
        if png.count > LockedAttachment.maximumPlainSize {
            message = String(localized: "A protected attachment can be at most 50 MB.")
        } else if let key = try? locks.publicKey() {
            if let encrypted = try? LockedFile.encrypt(png, to: key) { return (encrypted, key) }
            message = String(localized: "The file could not be encrypted.")
        } else {
            message = String(localized: "The keys of the protected notes cannot be read.")
        }
        attachmentFailure = AttachmentFailure(name: name, message: message)
        return nil
    }

    /// Whether `note` (or the file of a drawing) is protected, so that nothing readable of a drawing may be written
    /// for it.
    public func isDrawingProtected(_ path: String) -> Bool {
        if LockedAttachment.isProtected(VaultPath.name(of: path)) { return true }
        if let shown = openNotePath, shown != path, isProtectedNote(shown) { return true }
        return isProtectedNote(path)
    }

    /// The destinations of the embeds of `text`, the text of `note`, that show the drawing at `path`. When the file is
    /// gone, those that showed it (`known`) and a Markdown path that leads to it still count.
    private func drawingTargets(
        of path: String, in text: String, of note: String, known: Set<DrawingLink.Written> = []
    ) -> Set<DrawingLink.Written> {
        let index = NoteLinkIndex(root: root)
        // A link names a protected drawing by its plain path.
        let shown = LockedAttachment.plainPath(of: path) ?? path
        let exists = root.item(at: path) != nil
        return DrawingLink.targets(in: text) { target, isWikilink in
            if exists {
                return index.resolveAttachment(linkTarget: target, isWikilink: isWikilink, from: note)?.path == path
            }
            return known.contains(DrawingLink.Written(target: target, isWikilink: isWikilink))
                || !isWikilink && Self.relativePath(target, from: note) == shown
        }
    }

    private func drawingOrigin(of path: String, in note: OpenNote, occurrence: Int?) -> DrawingOrigin {
        let text = note.editor.text
        let targets = drawingTargets(of: path, in: text, of: note.path)
        var noteID: String?
        if case .valid(let id) = NoteIdentity.state(in: text) { noteID = id }
        return DrawingOrigin(
            path: note.path, drawing: path, noteID: noteID, targets: targets, occurrence: occurrence, session: self)
    }

    /// A note that was protected while its drawing was on the canvas takes nothing, wherever it is.
    private func isProtectedNow(_ origin: DrawingOrigin?) -> Bool {
        guard let origin else { return false }
        return [origin.path, origin.openedPath].contains { path in
            isProtectedNote(path) || existsOnDisk(path + "." + LockedFile.pathExtension)
        }
    }

    /// Puts the link of `copy` into the note that showed the drawing, else into a new note of the Inbox.
    private func link(
        _ copy: String, from origin: DrawingOrigin?, title: String, encrypted: Bool
    ) async -> DrawingLinkPlace {
        if let origin, await link(copy, intoNoteOf: origin, encrypted: encrypted) { return .note }
        // A protected drawing is never named in a readable note: a new protected one next to its note links it.
        if encrypted {
            guard let origin, let note = makeProtectedNote(linking: copy, beside: origin.path, title: title)
            else { return .nowhere }
            return .protectedNote(note)
        }
        let folder = captureFolder
        guard (try? requirePlainFolder(folder)) != nil else { return .nowhere }
        let future = VaultPath.join(folder, VaultSession.fileName(forTitle: title) + ".md")
        let text = AttachmentLink.text(for: copy, from: future, style: attachmentLinkStyle)
        let path = try? await writeCapturedNote(title: title, text: text + "\n")
        return path.map(DrawingLinkPlace.inbox) ?? .nowhere
    }

    /// The open note takes the link through its editor. One that was only closed takes none; one that was moved is
    /// followed to its new place.
    private func link(_ copy: String, intoNoteOf origin: DrawingOrigin, encrypted: Bool) async -> Bool {
        // An encrypted copy is named only in a protected note, a readable one only in a readable one.
        guard let path = await currentPath(of: origin), encrypted == isProtectedNote(path), !isHeldByMove(path)
        else {
            return false
        }
        let link = AttachmentLink.text(for: copy, from: path, style: attachmentLinkStyle)
        let linked = { (text: String) -> String in
            // A move rewrites relative destinations, so the note is read again for how it writes them now.
            let targets = self.drawingTargets(of: origin.drawingPath, in: text, of: path, known: origin.targets)
            return DrawingLink.inserting(link, into: text, behind: origin.occurrence, of: targets)
        }
        let key = VaultPath.normalized(path)
        let editors = [openNote].compactMap { $0 } + unsavedClosedNotes
        if let note = editors.first(where: { VaultPath.normalized($0.path) == key }) {
            if case .failed = note.status { return false }
            return note.conflict == nil && note.editor.applyTextChange(to: linked(note.editor.text))
        }
        // A locked note on the disk is encrypted: only its editor writes it.
        guard path != origin.openedPath, !isLockedPath(path) else { return false }
        do {
            let current = try vault.readNote(at: path)
            try vault.writeNote(linked(current), to: path, ifUnchangedFrom: current)
        } catch {
            return false
        }
        await handle([.changed(path)])
        return true
    }

    /// Where the note is: the path the moves in the app led to, else the note with its stable ID.
    private func currentPath(of origin: DrawingOrigin) async -> String? {
        if existsOnDisk(origin.path) {
            // Another note may have taken the place of one that was moved outside the app. A note whose ID was never
            // written has none here.
            let text = openNote?.path == origin.path ? openNote?.editor.text : try? vault.readNote(at: origin.path)
            var other: String?
            if let text, case .valid(let id) = NoteIdentity.state(in: text) { other = id }
            if other == nil || other == origin.noteID { return origin.path }
        }
        guard let id = origin.noteID, let found = try? await index?.note(stableID: id), existsOnDisk(found.path)
        else { return nil }
        return found.path
    }

    /// The biggest file of a drawing that is read: an encrypted one is a container, bigger than what is in it.
    nonisolated static func drawingReadLimit(isProtected: Bool) -> Int {
        isProtected
            ? LockedFile.maximumContainerSize(forPlainSize: DrawingFile.maximumFileSize) : DrawingFile.maximumFileSize
    }

    /// The bytes of the file and the strokes of the drawing in it; `session` decrypts a protected one in memory.
    private nonisolated static func readDrawing(
        _ url: URL, decryptedBy session: LockSession?
    ) -> (file: Data, drawing: Data)? {
        guard let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize,
            size <= drawingReadLimit(isProtected: session != nil), let file = try? Data(contentsOf: url)
        else { return nil }
        let png: Data? = if let session { try? session.decrypt(file) } else { file }
        guard let png, png.count <= DrawingFile.maximumFileSize, let drawing = DrawingFile.drawing(in: png) else {
            return nil
        }
        return (file, drawing)
    }
}

extension PreviewHost {
    public func preview(_ preview: PreviewController, openImage path: String, occurrence: Int?) {
        session?.drawingOpener?(path, occurrence)
    }
}
