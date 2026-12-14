import Foundation

/// What a vault shows first (docs/09, "Úvodní stránka"): when it is opened and when the last tab is closed. It is
/// stored in `.note62/vault.json`, so it is a setting of the vault and travels with it.
public enum HomePage: Equatable, Sendable {
    /// No home page: the window behaves as it does without the setting.
    case none
    /// One note of the vault (its path). The path follows a rename or a move of the note. A note that is gone
    /// stays named, and the home page then acts as ``none``.
    case note(String)
    /// The daily note of today, opened (and created from the template) like the command of the daily note.
    case dailyNote

    /// The page in the `homePage` object of the manifest. Anything unusable (an unknown kind, a path that is
    /// absolute, hidden or leaves the vault) is ``none``.
    init(stored: [String: String]?) {
        switch stored?["kind"] {
        case "daily":
            self = .dailyNote
        case "note":
            if let path = stored?["path"].flatMap(Self.usable) {
                self = .note(path)
            } else {
                self = .none
            }
        default:
            self = .none
        }
    }

    /// Value for `vault.json` (`nil` for none, so the key is left out).
    var stored: [String: String]? {
        switch self {
        case .none: nil
        case .dailyNote: ["kind": "daily"]
        case .note(let path): ["kind": "note", "path": path]
        }
    }

    /// A relative path of a note without `.`, `..` and hidden components.
    static func usable(_ path: String) -> String? {
        guard !path.hasPrefix("/"), !path.unicodeScalars.contains("\0") else { return nil }
        let parts = VaultPath.components(path)
        guard !parts.isEmpty, !parts.contains(where: { $0 == "." || $0 == ".." || $0.hasPrefix(".") }) else {
            return nil
        }
        return parts.joined(separator: "/")
    }

    /// The page after the items moved (`from` to `to`): a note that was renamed, moved or was in a moved folder
    /// has its new path.
    func following(_ moves: [(from: String, to: String)]) -> HomePage {
        guard case .note(let path) = self else { return self }
        for move in moves where VaultPath.isDescendant(path, of: move.from) {
            let rest = VaultPath.components(path).dropFirst(VaultPath.components(move.from).count)
            return .note(([move.to] + rest).joined(separator: "/"))
        }
        return self
    }
}

extension Vault {
    /// The home page as it is in `vault.json` now (another window or device may have changed it).
    public func loadHomePage() -> HomePage {
        let url = rootURL.appendingPathComponent(Self.metadataFolderName).appendingPathComponent("vault.json")
        guard let manifest = try? Self.readManifestAndBytesOnce(at: url).manifest else {
            return HomePage(stored: self.manifest.homePage)
        }
        return HomePage(stored: manifest.homePage)
    }

    /// Sets the home page and writes `vault.json` (nothing is written when it stays as it is).
    public func setHomePage(_ page: HomePage) throws {
        try updateHomePage { _ in page }
    }

    /// The home page follows notes that were renamed or moved. Nothing is written when it is not affected.
    public func followHomePage(_ moves: [(from: String, to: String)]) throws {
        try updateHomePage { $0.following(moves) }
    }

    /// Reads the manifest, applies `change` to the page and writes the file atomically under the lock of
    /// `vault.json`, so the roles and the unknown keys of the file stay as they are.
    private func updateHomePage(_ change: (HomePage) -> HomePage) throws {
        try serializingFolderRoles(requireLock: true) { _ in try applyHomePageChange(change) }
    }

    /// The part of ``updateHomePage(_:)`` that runs under the lock of `vault.json` (the caller holds it).
    func applyHomePageChange(_ change: (HomePage) -> HomePage) throws {
        do {
            let manifestURL = rootURL.appendingPathComponent(Self.metadataFolderName)
                .appendingPathComponent("vault.json")
            var (current, existing) = try Self.readManifestAndBytes(at: manifestURL)
            let before = HomePage(stored: current.homePage)
            let after = change(before)
            guard after != before else { return }
            current.homePage = after.stored
            let data = try Self.encodeManifest(current, keepingUnknownKeysOf: existing)
            let directory = try openDirectory([Self.metadataFolderName], create: false, path: manifestURL.path)
            defer { close(directory) }
            try AtomicFile.write(data, inDirectory: directory, name: "vault.json", path: manifestURL.path)
        }
    }
}
