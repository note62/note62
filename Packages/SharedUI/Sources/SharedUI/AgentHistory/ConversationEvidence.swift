import CryptoKit
import Foundation
import VaultKit

/// Which notes the text of a saved conversation may hold (docs/08 "Historie konverzací", docs/16).
///
/// The agent never gets the text of a protected note, so a conversation cannot hold it while the note is protected. A
/// note protected later may have been read before: the record keeps the notes whose text entered the conversation
/// (the context, what the tools returned, the changes the agent suggested), and protecting one of them encrypts the
/// conversation. What cannot be named is kept as "open ended" and counts as every note (fail closed).
struct ConversationEvidence: Codable, Equatable, Sendable {
    /// Vault-relative paths of notes (`Folder/Note.md`, never the `.n62lock` form) whose text entered the conversation.
    private(set) var paths: [String] = []
    /// The agent may have read notes this list does not name (a search or a command of an ACP agent, a read without a
    /// path): any newly protected note may be in the conversation.
    var isOpenEnded = false

    /// The path of a note without the suffix of a protected one, normalized.
    static func plain(_ path: String) -> String {
        var result = VaultPath.normalized(path)
        if result.lowercased().hasSuffix(Vault.lockedSuffix) {
            result = String(result.dropLast(Vault.lockedSuffix.count))
        }
        return result
    }

    fileprivate static func key(_ path: String) -> String {
        VaultPath.components(path).map(VaultPath.folded).joined(separator: "/")
    }

    mutating func add(_ path: String) {
        let plain = Self.plain(path)
        guard !plain.isEmpty, !paths.contains(plain) else { return }
        paths.append(plain)
    }

    mutating func add(contentsOf more: [String]) {
        for path in more { add(path) }
    }

    /// The paths follow notes and folders that were moved or renamed in the app.
    mutating func follow(_ moves: [(from: String, to: String)]) {
        guard !moves.isEmpty else { return }
        // The evidence names notes by their plain name, a locked note moves as `Note.md.n62lock` (docs/16).
        let moves = moves.map { (from: Self.plain($0.from), to: Self.plain($0.to)) }
        var moved: [String] = []
        for path in paths {
            let target = VaultSession.moved(path, by: moves)
            if !moved.contains(target) { moved.append(target) }
        }
        paths = moved
    }

    /// Whether the text of a note that is protected now may be in the conversation.
    ///
    /// A note of the list that is protected now (itself or by its folder) is in it: the text entered while the note was
    /// not protected (the agent never gets a protected one), so whenever the note was protected since, it is affected.
    /// The rest cannot be told by name: an open ended list, and a note of the list that is not where it was (moved or
    /// deleted outside the app) may hide any note that is protected now and was not when the conversation began.
    ///
    /// - Parameters:
    ///   - protected: the notes and folders protected now, as `VaultSession.protectedPaths` names them
    ///     (`Note.md.n62lock`, `folder:Path`), with the ones that are about to be.
    ///   - started: the `ProtectionDigest`s of what was protected when the conversation began (`nil`: not known, so
    ///     everything protected counts as new).
    ///   - exists: whether a vault-relative path is a file now.
    func isAffected(protected: Set<String>, started: Set<String>?, exists: (String) -> Bool) -> Bool {
        guard !protected.isEmpty else { return false }
        let notes = Set(protected.filter { !$0.hasPrefix("folder:") }.map { Self.key(Self.plain($0)) })
        let folders = protected.filter { $0.hasPrefix("folder:") }.map {
            VaultPath.components(String($0.dropFirst(7))).map(VaultPath.folded)
        }
        for path in paths {
            if notes.contains(Self.key(path)) { return true }
            let parts = VaultPath.components(path).map(VaultPath.folded)
            if folders.contains(where: { $0.count <= parts.count && zip($0, parts).allSatisfy { $0 == $1 } }) {
                return true
            }
        }
        let hasNew = protected.contains { !(started?.contains(ProtectionDigest.of($0)) ?? false) }
        guard hasNew else { return false }
        if isOpenEnded { return true }
        return paths.contains { !exists($0) && !exists($0 + Vault.lockedSuffix) }
    }
}

/// A short digest of a protected path: the files of the history keep what was protected when a conversation began
/// without the names of the protected notes, and small however many notes are protected.
enum ProtectionDigest {
    static func of(_ protected: String) -> String {
        let isFolder = protected.hasPrefix("folder:")
        let path = isFolder ? String(protected.dropFirst(7)) : ConversationEvidence.plain(protected)
        let key =
            (isFolder ? "folder:" : "note:") + VaultPath.components(path).map(VaultPath.folded).joined(separator: "/")
        return SHA256.hash(data: Data(key.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
    }

    static func set(_ protected: Set<String>) -> Set<String> { Set(protected.map(of)) }
}
