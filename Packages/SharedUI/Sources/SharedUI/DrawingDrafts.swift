import Foundation
import VaultKit

/// A drawing that is not finished, kept while the app is in the background, where the system may end it (docs/05).
/// It lies in the Application Support of the app, never in the vault, and only for a note that is not protected. A
/// draft that is found again becomes a new note of the Inbox, like a voice note that was left.
public struct DrawingDrafts: Sendable {
    private let directory: URL

    public init(applicationSupport: URL, vaultID: UUID) {
        directory = VaultSupportFolder.root(applicationSupport: applicationSupport, vaultID: vaultID)
            .appendingPathComponent("Drawings", isDirectory: true)
    }

    private func file(_ id: UUID) -> URL {
        directory.appendingPathComponent(id.uuidString + "." + DrawingFile.fileExtension)
    }

    /// Keeps `png` as the draft `id`; `nil` (nothing drawn or nothing changed any more) removes an earlier one.
    public func keep(_ png: Data?, id: UUID) {
        guard let png else { return discard(id: id) }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        #if os(iOS)
        try? png.write(to: file(id), options: [.atomic, .completeFileProtection])
        #else
        try? png.write(to: file(id), options: .atomic)
        #endif
    }

    public func discard(id: UUID) {
        try? FileManager.default.removeItem(at: file(id))
    }

    /// Stores the drafts that were left, each in a new note `name` of the Inbox. Returns the paths of the notes; a
    /// draft that cannot be stored stays for the next time.
    @MainActor
    public func recover(into session: VaultSession, name: String) async -> [String] {
        let files =
            (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        var notes: [String] = []
        for url in files {
            guard let data = try? Data(contentsOf: url), DrawingFile.drawing(in: data) != nil,
                let note = try? await session.captureSources([.drawing(data, base: name)], title: name)
            else { continue }
            try? FileManager.default.removeItem(at: url)
            notes.append(note.path)
        }
        return notes
    }
}
