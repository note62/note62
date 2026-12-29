import Foundation
import LockKit

/// The PDF of a scan that waits for the answer where it goes, kept on the device like an unfinished drawing
/// (``DrawingDrafts``, docs/05): when the system ends the app or the vault cannot be written, it becomes a new note
/// of the Inbox later.
public struct ScanDrafts: Sendable {
    let files: DrawingDrafts

    public init(applicationSupport: URL, vaultID: UUID) {
        files = DrawingDrafts(
            applicationSupport: applicationSupport, vaultID: vaultID, folder: "Scans", fileExtension: "pdf")
    }

    /// Stores the scans that were left, each in a new note `name` of the Inbox. Returns the paths of the notes.
    @MainActor
    public func recover(into session: VaultSession, name: String) async -> [String] {
        await files.recover(while: session, name: name) { id, pdf, _ in
            guard pdf.starts(with: Data("%PDF".utf8)) else { return nil }
            guard !session.isProtectionUnclear(of: session.captureFolder) else { return nil }
            // The Inbox is protected: the scan cannot go there by itself and must not wait readable.
            if session.sealsKeptScans {
                guard session.sealKeptScan(pdf, id: id, in: self),
                    let note = session.noteForKeptScan(id, in: self, title: name)
                else { return nil }
                return note
            }
            return try? await session.captureSources([.image(pdf, fileExtension: "pdf")], title: name).path
        }
    }
}

extension VaultSession {
    /// The attachments of the Inbox, where a kept scan goes by itself, are protected (or may be): a scan that waits is
    /// only written encrypted, and becomes a new protected note of the Inbox like the drawing of a protected note
    /// (``noteForKeptDrawing(ofProtected:beside:title:)``).
    var sealsKeptScans: Bool { protectionOfAttachments(inFolder: captureFolder) != .readable }

    /// Writes the waiting scan encrypted, or keeps it as ``DrawingDrafts`` keeps it when the Inbox is not protected.
    /// `false` when nothing was written: without the keys nothing readable is added and nothing is removed.
    @discardableResult
    func sealKeptScan(_ pdf: Data, id: UUID, in drafts: ScanDrafts) -> Bool {
        guard sealsKeptScans else { return drafts.files.keep(pdf, id: id) }
        guard pdf.count <= LockedAttachment.maximumPlainSize else {
            reportOversizedAttachment(name: "Scan.pdf")
            return false
        }
        locks.refresh()
        return drafts.files.keepEncrypted(pdf, id: id, beside: captureFolder + "/", to: try? locks.publicKey())
    }

    /// The protected note of the Inbox made from the sealed scan `id`; the draft goes when it is made.
    func noteForKeptScan(_ id: UUID, in drafts: ScanDrafts, title: String) -> String? {
        guard
            let note = noteForKeptDrawing(
                ofProtected: drafts.files.encryptedFile(id), beside: captureFolder + "/", title: title)
        else { return nil }
        drafts.files.discard(id: id)
        return note
    }
}

/// Keeps a scan that is on screen away from the recovery. It gives the scan back when whoever holds it goes away
/// without an answer, as a closed window does.
final class ScanHold: Sendable {
    private let files: DrawingDrafts
    private let id: UUID

    @MainActor
    init(_ id: UUID, in files: DrawingDrafts) {
        self.files = files
        self.id = id
        files.hold(id)
    }

    deinit {
        let (files, id) = (files, id)
        Task { @MainActor in files.release(id) }
    }
}
