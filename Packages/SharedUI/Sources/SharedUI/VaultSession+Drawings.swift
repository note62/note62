import Foundation
import PreviewKit
import VaultKit

/// A drawing that is open on the canvas: the file it came from, as it was read.
public struct EditableDrawing: Equatable, Sendable {
    public let path: String
    /// The data of the strokes (`PKDrawing`).
    public let drawing: Data
    /// The bytes of the file; it is only replaced while it still has them.
    public let original: Data
}

/// What "Done" on the canvas of an existing drawing came to.
public enum DrawingSave: Equatable, Sendable {
    case overwritten
    /// The file changed or disappeared meanwhile: stored as a new file at this path.
    case savedAsNew(String)
    /// Nothing was written; ``VaultSession/attachmentFailure`` says why.
    case failed
}

/// Drawings (docs/05): PNG files with their strokes inside (`DrawingFile`), made and edited on iOS.
extension VaultSession {
    /// The drawing behind the picture `path`, when it can be edited: `nil` for another picture, a damaged file or
    /// one of a newer format, and for anything protected (or shown in a protected note), where the new version
    /// would be written unencrypted.
    public func drawingToEdit(at path: String) async -> EditableDrawing? {
        guard !isStopped, root.item(at: path)?.isAttachment == true, !isDrawingProtected(path),
            let url = try? vault.url(for: path)
        else { return nil }
        let read = await Task.detached(priority: .userInitiated) { Self.readDrawing(url) }.value
        return read.map { EditableDrawing(path: path, drawing: $0.drawing, original: $0.file) }
    }

    /// Stores a new drawing and puts its link at the caret of the note `note`, with the rules of a photo of the
    /// camera: it exists nowhere else, so for a note that was closed meanwhile it goes into a new note of the Inbox.
    /// `false` when nothing was stored.
    public func insertDrawing(_ png: Data, into note: String, name: String) async -> Bool {
        await insertCapture(.drawing(png, base: name), into: note, title: name)
    }

    /// Writes a new version of `drawing` over its file, atomically and only while the file is the one that was
    /// opened; otherwise the new version is kept as a new file.
    public func saveDrawing(_ png: Data, over drawing: EditableDrawing) -> DrawingSave {
        guard !isStopped else { return .failed }
        guard !isDrawingProtected(drawing.path) else {
            reportProtectedAttachment()
            return .failed
        }
        do {
            try vault.replaceFile(png, at: drawing.path, ifBytesUnchangedFrom: drawing.original)
            drawingOverwritten?()
            return .overwritten
        } catch VaultError.conflict, VaultError.notFound {
            return storeDrawingCopy(png, of: drawing.path).map(DrawingSave.savedAsNew) ?? .failed
        } catch {
            attachmentFailure = AttachmentFailure(
                name: VaultPath.name(of: drawing.path), message: (error as NSError).localizedDescription)
            return .failed
        }
    }

    /// Whether `note` (or the file of a drawing) is protected, so that no drawing may be written for it.
    public func isDrawingProtected(_ path: String) -> Bool {
        if let shown = openNotePath, shown != path, takesNoAttachments(shown) { return true }
        return takesNoAttachments(path)
    }

    private nonisolated static func readDrawing(_ url: URL) -> (file: Data, drawing: Data)? {
        guard let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize,
            size <= DrawingFile.maximumFileSize, let file = try? Data(contentsOf: url),
            let drawing = DrawingFile.drawing(in: file)
        else { return nil }
        return (file, drawing)
    }
}

extension PreviewHost {
    public func preview(_ preview: PreviewController, openImage path: String) {
        session?.drawingOpener?(path)
    }
}
