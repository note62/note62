import Foundation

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
        await files.recover(while: session, name: name) { pdf in
            guard pdf.starts(with: Data("%PDF".utf8)) else { return nil }
            return try? await session.captureSources([.image(pdf, fileExtension: "pdf")], title: name).path
        }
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
