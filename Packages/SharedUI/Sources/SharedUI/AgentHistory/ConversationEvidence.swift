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

    private static func key(_ path: String) -> String {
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
        var moved: [String] = []
        for path in paths {
            let target = VaultSession.moved(path, by: moves)
            if !moved.contains(target) { moved.append(target) }
        }
        paths = moved
    }

    /// Whether protecting `added` may put the text of a note of this conversation out of reach of the agent: a note
    /// of the list is protected (itself or by its folder), the list is open ended, or a note of the list is not where
    /// it was (moved or deleted outside the app, so it cannot be told whether it is the protected one).
    ///
    /// - Parameters:
    ///   - added: the notes and folders protected since the conversation began, as `VaultSession.protectedPaths` names
    ///     them (`Note.md.n62lock`, `folder:Path`).
    ///   - exists: whether a vault-relative path is a file now.
    func isAffected(by added: Set<String>, exists: (String) -> Bool) -> Bool {
        guard !added.isEmpty else { return false }
        if isOpenEnded { return true }
        let notes = Set(added.filter { !$0.hasPrefix("folder:") }.map { Self.key(Self.plain($0)) })
        let folders = added.filter { $0.hasPrefix("folder:") }.map {
            VaultPath.components(String($0.dropFirst(7))).map(VaultPath.folded)
        }
        for path in paths {
            if notes.contains(Self.key(path)) { return true }
            let parts = VaultPath.components(path).map(VaultPath.folded)
            if folders.contains(where: { $0.count <= parts.count && zip($0, parts).allSatisfy { $0 == $1 } }) {
                return true
            }
            if !exists(path) && !exists(path + Vault.lockedSuffix) { return true }
        }
        return false
    }
}
