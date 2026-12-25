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
        await files.recover(while: session) { pdf in
            guard pdf.starts(with: Data("%PDF".utf8)) else { return nil }
            return try? await session.captureSources([.image(pdf, fileExtension: "pdf")], title: name).path
        }
    }
}
