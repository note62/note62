import Foundation
import LockKit
import VaultKit

extension VaultSession {
    /// Whether today's daily note takes no attachment: it is protected, or lies in a protected folder.
    var isDailyNoteProtected: Bool {
        let path = DailyNote.path(for: now(), settings: settings)
        return root.item(at: path + "." + LockedFile.pathExtension) != nil || isProtectedNote(path)
    }

    /// Whether the note at `path` can be chosen as the destination of a scan.
    public func acceptsScan(_ path: String) -> Bool {
        root.item(at: path)?.kind == .note && !isProtectedNote(path)
            && root.item(at: path + "." + LockedFile.pathExtension) == nil
    }

    /// Stores `pdf` next to the note at `path` and adds its link as the last paragraph of the note.
    func appendScan(_ pdf: Data, toNote path: String) async throws {
        guard !isStopped else { throw QuickCaptureError.failed(message: "") }
        guard acceptsScan(path) else { throw QuickCaptureError.locked }
        attachmentFailure = nil
        let stored = storeAttachments([.image(pdf, fileExtension: "pdf")], forNote: path)
        guard let file = stored.first else {
            let message = attachmentFailure?.message ?? ""
            attachmentFailure = nil
            throw QuickCaptureError.failed(message: message)
        }
        let link = AttachmentLink.text(for: file, from: path, style: attachmentLinkStyle)
        do {
            try await appendLine(link, to: path, asParagraph: true)
        } catch {
            // The scan stays where it waits; a file that no note links to would only be left over.
            if let url = try? vault.url(for: file) { try? FileManager.default.removeItem(at: url) }
            await handle([.changed(file)])
            throw error
        }
    }

    /// Stores the scan where the user chose. Returns the path of the note that shows it. `willStore` gets the folder of
    /// that note right before anything is written.
    func storeScan(
        _ pdf: Data, to destination: ScanDestination, title: String, willStore: (String) -> Void = { _ in }
    ) async throws -> String {
        switch destination {
        case .inbox:
            willStore(captureFolder)
            return try await captureSources([.image(pdf, fileExtension: "pdf")], title: title).path
        case .note(let path):
            willStore(VaultPath.parent(of: path))
            try await appendScan(pdf, toNote: path)
            return path
        case .dailyNote:
            vault.refreshFolderRoles(replayingMoves: false)
            applyFolderRoles(to: loadedSettings)
            guard dailyNotesEnabled, !isDailyNoteProtected else { throw QuickCaptureError.locked }
            // The note is made by the usual rules when it does not exist yet, without being opened.
            guard let path = await openDailyNote(reveal: false) else { throw QuickCaptureError.failed(message: "") }
            willStore(VaultPath.parent(of: path))
            try await appendScan(pdf, toNote: path)
            return path
        }
    }
}
