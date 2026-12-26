import Foundation

/// The folders the window of the Share extension offers besides the Inbox and WebClips (docs/10): a small list the
/// app leaves in the shared container, for the vault it used last. A locked folder, and anything in one, is never in
/// it: not even its name leaves the vault.
public struct SharePlaces: Codable, Equatable, Sendable {
    static let fileName = "SharePlaces.json"

    /// The vault the folders are of.
    public var vault: UUID
    /// Vault paths, in the order of the tree.
    public var folders: [String]

    public init(vault: UUID, folders: [String]) {
        self.vault = vault
        self.folders = folders
    }

    /// The list of `vault`: `folders` without the locked ones (and everything under them) and without `offered`
    /// (the folders the window offers anyway).
    public static func list(vault: UUID, folders: [String], locked: Set<String>, offered: [String]) -> SharePlaces {
        let visible = folders.filter { folder in
            !offered.contains(folder) && !locked.contains { VaultPath.isDescendant(folder, of: $0) }
        }
        return SharePlaces(vault: vault, folders: visible)
    }

    /// The list in `container`, `nil` when the app has written none (or it cannot be read).
    public static func load(from container: URL) -> SharePlaces? {
        guard let data = try? Data(contentsOf: container.appending(path: fileName)) else { return nil }
        return try? JSONDecoder().decode(SharePlaces.self, from: data)
    }

    public func save(to container: URL) throws {
        try FileManager.default.createDirectory(at: container, withIntermediateDirectories: true)
        try SharedContainer.write(try JSONEncoder().encode(self), to: container.appending(path: Self.fileName))
    }
}
