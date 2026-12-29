import Foundation
import LockKit
import VaultKit

/// Photos of the camera (and scans made for a note) that could not be written into the vault. They exist nowhere else,
/// so they are kept on the device like an unfinished drawing (``DrawingDrafts``, docs/05) and become notes of the
/// Inbox later.
public struct CaptureDrafts: Sendable {
    private let applicationSupport: URL
    private let vaultID: UUID

    public init(applicationSupport: URL, vaultID: UUID) {
        self.applicationSupport = applicationSupport
        self.vaultID = vaultID
    }

    private func photos(_ fileExtension: String) -> DrawingDrafts {
        DrawingDrafts(
            applicationSupport: applicationSupport, vaultID: vaultID, folder: "Photos", fileExtension: fileExtension)
    }

    /// Keeps a photo or a scan, made for `note` when there is one. It is only written encrypted when the note or the
    /// Inbox is protected, or when that is not known. `false` when nothing was written.
    @MainActor
    func keep(_ source: AttachmentSource, for session: VaultSession, note: String? = nil) -> Bool {
        // Without its location, as in the vault: the content of an encrypted draft is stored as it is.
        guard case .image(let original, let fileExtension) = source, !original.isEmpty,
            let data = session.withoutPhotoLocation(original, name: "photo." + fileExtension)
        else { return false }
        let clean = AttachmentNaming.cleanExtension(fileExtension)
        // A scan waits with the others.
        let files =
            clean == "pdf"
            ? ScanDrafts(applicationSupport: applicationSupport, vaultID: vaultID).files : photos(clean)
        let id = UUID()
        let inbox = session.captureFolder + "/"
        if let note, let original = session.protectedOriginal(of: note) {
            return files.keepEncrypted(data, id: id, beside: original, to: session.draftKey)
        }
        let protection = note.map { session.protectionOfAttachments(of: $0) } ?? .readable
        if let note, protection == .encrypted {
            return files.keepEncrypted(data, id: id, beside: note, to: session.draftKey)
        }
        guard session.sealsKeptScans || protection == .unknown else { return files.keep(data, id: id) }
        return files.keepEncrypted(data, id: id, beside: inbox, to: session.draftKey)
    }

    /// Stores the photos that were kept, each in a new note `name`. Returns the paths of the notes; what cannot be
    /// stored stays for the next time. The scans are stored by ``ScanDrafts/recover(into:name:)``.
    @MainActor
    public func recover(into session: VaultSession, name: String) async -> [String] {
        await photos("jpg").recover(while: session, name: name) { _, data, fileExtension in
            try? await session.captureToInbox(.image(data, fileExtension: fileExtension), title: name)
        }
    }
}

extension VaultSession {
    fileprivate var draftKey: LockPublicKey? {
        locks.refresh()
        return try? locks.publicKey()
    }

    /// The path of the protected note that `note` is, or became meanwhile; `nil` for a readable one.
    func protectedOriginal(of note: String) -> String? {
        if isProtectedNote(note) { return note }
        let locked = note + "." + LockedFile.pathExtension
        return root.item(at: locked) == nil ? nil : locked
    }

    nonisolated static var captureKeptMessage: String {
        String(
            localized:
                "It could not be saved now. It is kept on this device and becomes a note of the Inbox as soon as possible."
        )
    }

    /// Stores a photo as a new note `title` of the Inbox; in a protected Inbox both the photo and the note are
    /// encrypted (the public key is enough). Returns the path of the note.
    func captureToInbox(_ source: AttachmentSource, title: String) async throws -> String {
        let folder = captureFolder
        refreshLockedFolders()
        guard isInLockedFolder(folder) else { return try await captureSources([source], title: title).path }
        guard !isHeldByMove(folder) else { throw QuickCaptureError.failed(message: "") }
        attachmentFailure = nil
        let planned = VaultPath.join(folder, Self.fileName(forTitle: title) + ".md." + LockedFile.pathExtension)
        guard let attachment = storeAttachments([source], forNote: planned).first,
            let note = makeProtectedNote(linking: attachment, beside: folder + "/", title: title)
        else {
            let message = attachmentFailure?.message ?? ""
            attachmentFailure = nil
            throw QuickCaptureError.failed(message: message)
        }
        return note
    }
}
