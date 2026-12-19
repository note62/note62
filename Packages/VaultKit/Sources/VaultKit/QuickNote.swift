import Foundation

/// The note of the quick note (the desk under the icon in the menu bar, docs/09): a role of the vault like the roles
/// of folders, stored as a path in `.note62/vault.json` (`quickNote`), so it is a setting of the vault and travels
/// with it. The path follows a rename or a move of the note or of a folder above it. A note that is gone (deleted,
/// in the trash) stays named: the desk makes it again under that name.
public enum QuickNote {
    /// A relative path of a note without `.`, `..` and hidden components, or `nil` for anything else. A locked note is
    /// named by its logical path (`A.md`, not the file `A.md.n62lock`), so the role survives unlocking it.
    static func usable(_ path: String?) -> String? {
        path.flatMap(HomePage.usable).map(logical)
    }

    /// The path after the items moved (`from` to `to`). The path of the role is the logical one of a note (`A.md`), a
    /// locked note is the file `A.md.n62lock`: a move of that file moves the note, and locking or unlocking (the same
    /// note under the other name) moves nothing.
    static func following(_ path: String?, _ moves: [(from: String, to: String)]) -> String? {
        guard let path else { return nil }
        for move in moves {
            let from = logical(move.from)
            let to = logical(move.to)
            guard from != to, VaultPath.isDescendant(path, of: from) else { continue }
            let rest = VaultPath.components(path).dropFirst(VaultPath.components(from).count)
            return ([to] + rest).joined(separator: "/")
        }
        return path
    }

    private static func logical(_ path: String) -> String {
        path.hasSuffix(Vault.lockedSuffix) ? String(path.dropLast(Vault.lockedSuffix.count)) : path
    }
}

extension Vault {
    /// The note of the quick note as it is in `vault.json` now (another window or device may have changed it), or
    /// `nil` when the vault has none yet.
    public func loadQuickNote() -> String? {
        let url = rootURL.appendingPathComponent(Self.metadataFolderName).appendingPathComponent("vault.json")
        guard let manifest = try? Self.readManifestAndBytesOnce(at: url).manifest else {
            return QuickNote.usable(self.manifest.quickNote)
        }
        return QuickNote.usable(manifest.quickNote)
    }

    /// Chooses the note of the quick note (`nil` takes the role away) and writes `vault.json`.
    /// - Throws: ``VaultError/invalidPath(_:)`` for a path no note can have (absolute, hidden, `..`).
    public func setQuickNote(_ path: String?) throws {
        let usable: String? = try path.map {
            guard let usable = QuickNote.usable($0) else { throw VaultError.invalidPath($0) }
            return usable
        }
        try updateQuickNote { _ in usable }
    }

    /// Gives the quick note the role of `path` only while no note has it (the first use of the desk, or an
    /// existing `Capture.md`): a choice another device made meanwhile is never overwritten.
    /// - Returns: the note that has the role afterwards.
    @discardableResult
    public func adoptQuickNote(_ path: String) throws -> String {
        var result = path
        try updateQuickNote { current in
            if let current {
                result = current
                return current
            }
            return QuickNote.usable(path)
        }
        return result
    }

    /// A vault from before the quick note was a role: an existing `Capture.md` (or the file of it locked) in the Inbox
    /// folder gets the role once, when the vault is opened, so a rename or a move in the tree carries it along. Nothing
    /// else is touched; a failure to write leaves the vault as it was (the desk still finds `Capture.md` by name).
    func adoptLegacyQuickNote() {
        guard manifest.quickNote == nil else { return }
        let legacy = (folder(for: .inbox) ?? "Inbox") + "/Capture.md"
        let exists = [legacy, legacy + Self.lockedSuffix].contains { name in
            guard let url = try? url(for: name) else { return false }
            return FileKind.of(path: url.path) == .file
        }
        if exists { _ = try? adoptQuickNote(legacy) }
    }

    private func updateQuickNote(_ change: (String?) -> String?) throws {
        try serializingFolderRoles(requireLock: true) { _ in try applyQuickNoteChange(change) }
    }

    /// The part of ``updateQuickNote(_:)`` that runs under the lock of `vault.json` (the caller holds it).
    func applyQuickNoteChange(_ change: (String?) -> String?) throws {
        let manifestURL = rootURL.appendingPathComponent(Self.metadataFolderName).appendingPathComponent("vault.json")
        var (current, existing) = try Self.readManifestAndBytes(at: manifestURL)
        let before = QuickNote.usable(current.quickNote)
        let after = change(before)
        guard after != before else { return }
        current.quickNote = after
        let data = try Self.encodeManifest(current, keepingUnknownKeysOf: existing)
        let directory = try openDirectory([Self.metadataFolderName], create: false, path: manifestURL.path)
        defer { close(directory) }
        try AtomicFile.write(data, inDirectory: directory, name: "vault.json", path: manifestURL.path)
    }
}
