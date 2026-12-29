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
    /// The Inbox or WebClips is a protected folder: it takes a note, but no files.
    public var inboxIsLocked: Bool
    public var webClipsIsLocked: Bool

    public init(vault: UUID, folders: [String], inboxIsLocked: Bool = false, webClipsIsLocked: Bool = false) {
        self.vault = vault
        self.folders = folders
        self.inboxIsLocked = inboxIsLocked
        self.webClipsIsLocked = webClipsIsLocked
    }

    /// A list written before files could be shared tells nothing about locks.
    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            vault: try values.decode(UUID.self, forKey: .vault),
            folders: try values.decode([String].self, forKey: .folders),
            inboxIsLocked: try values.decodeIfPresent(Bool.self, forKey: .inboxIsLocked) ?? false,
            webClipsIsLocked: try values.decodeIfPresent(Bool.self, forKey: .webClipsIsLocked) ?? false)
    }

    /// Whether files can be saved to `place`. A listed folder is not locked.
    public func takesFiles(_ place: ShareClipPlace) -> Bool {
        switch place {
        case .inbox: !inboxIsLocked
        case .webClips: !webClipsIsLocked
        case .folder: true
        }
    }

    /// The list of `vault`: `folders` without the locked ones (and everything under them) and without `inbox` and
    /// `webClips` (the folders the window offers anyway; of those only whether they are locked is told). When it is not
    /// known which folders are locked (`isUnclear`), no folder is named.
    public static func list(
        vault: UUID, folders: [String], locked: Set<String>, isUnclear: Bool = false, inbox: String, webClips: String
    ) -> SharePlaces {
        func isLocked(_ folder: String) -> Bool { locked.contains { VaultPath.isDescendant(folder, of: $0) } }
        let named = isUnclear ? [] : folders.filter { $0 != inbox && $0 != webClips && !isLocked($0) }
        return SharePlaces(
            vault: vault, folders: named,
            inboxIsLocked: isLocked(inbox), webClipsIsLocked: isLocked(webClips))
    }

    /// The list in `container`, `nil` when the app has written none (or it cannot be read).
    public static func load(from container: URL) -> SharePlaces? {
        guard let data = try? Data(contentsOf: container.appending(path: fileName)) else { return nil }
        return try? JSONDecoder().decode(SharePlaces.self, from: data)
    }

    /// Removes the list when it is of one of `vaults`.
    public static func remove(ofVaults vaults: [UUID], in container: URL) {
        guard let places = load(from: container), vaults.contains(places.vault) else { return }
        try? FileManager.default.removeItem(at: container.appending(path: fileName))
    }

    public func save(to container: URL) throws {
        try FileManager.default.createDirectory(at: container, withIntermediateDirectories: true)
        try SharedContainer.write(try JSONEncoder().encode(self), to: container.appending(path: Self.fileName))
    }
}
