import AgentKit
import Foundation
import VaultKit

// The folders excluded from the agent and from Spotlight are stored as paths (docs/08, "Soukromí"), so a rename or a
// move in the app has to take them along, or the notes under the new path become readable. Before the files move the
// new paths are excluded as well; after it the old ones are dropped from the list of the vault. The list of Spotlight
// is one for every vault: nothing is taken out of it (another vault may have a folder of the old name).

extension Notification.Name {
    /// The excluded folders of a vault (`object` is its `UUID`) are about to be rewritten: whoever keeps a copy of the
    /// settings gives the vault settings of its own now.
    static let excludedFoldersWillMove = Notification.Name("note62.excludedFoldersWillMove")
    /// The stored excluded folders of a vault (`object`) changed because of a move; `userInfo["moving"]` says whether
    /// the move goes on.
    static let excludedFoldersDidMove = Notification.Name("note62.excludedFoldersDidMove")
}

/// What one rename or move does to the excluded folders.
struct ExclusionMove: Sendable, Equatable {
    struct Entry: Sendable, Equatable {
        var old: String
        var new: String
    }

    /// The excluded folders of the vault that move.
    var agent: [Entry] = []
    /// The list of the vault before the move (the block of `AGENTS.md` names these).
    var agentBefore: [String] = []
    /// The paths this move added to the list of Spotlight.
    var spotlightAdded: [String] = []
    /// Whether the list of Spotlight is touched at all.
    var spotlight = false

    var isEmpty: Bool { agent.isEmpty && !spotlight }

    /// The excluded folders that are, or lie in, something that moves. Compared like `AgentNoteAccess` compares them
    /// (case and Unicode form folded).
    static func entries(of folders: [String], by moves: [(from: String, to: String)]) -> [Entry] {
        folders.compactMap { folder in
            let parts = VaultPath.components(folder)
            for move in moves {
                let from = VaultPath.components(move.from).map(VaultPath.folded)
                guard !from.isEmpty, parts.count >= from.count,
                    zip(from, parts).allSatisfy({ $0 == VaultPath.folded($1) })
                else { continue }
                let new = (VaultPath.components(move.to) + parts.dropFirst(from.count)).joined(separator: "/")
                return new == folder ? nil : Entry(old: folder, new: new)
            }
            return nil
        }
    }

    static func unique(_ folders: [String]) -> [String] {
        var seen = Set<String>()
        return folders.filter { seen.insert($0).inserted }
    }
}

extension VaultSession {
    /// Excludes the new paths of the excluded folders that `moves` takes along, before a file moves.
    func beginExclusionMove(_ moves: [(from: String, to: String)]) -> ExclusionMove {
        var move = ExclusionMove()
        guard let preferences else { return move }
        let store = UserDefaultsAgentSettingsStore(defaults: preferences)
        let agents = storedAgentSettings(store)
        move.agent = ExclusionMove.entries(of: agents.excludedFolders, by: moves)
        move.agentBefore = agents.excludedFolders
        var spotlight = SpotlightSettingsStore.load(preferences)
        let shared = ExclusionMove.entries(of: spotlight.excludedFolders, by: moves)
        move.spotlight = !shared.isEmpty
        move.spotlightAdded = ExclusionMove.unique(shared.map(\.new)).filter { !spotlight.excludedFolders.contains($0) }
        guard !move.isEmpty else { return move }
        if !move.spotlightAdded.isEmpty {
            spotlight.excludedFolders += move.spotlightAdded
            spotlight.excludedFolders.sort { $0.localizedStandardCompare($1) == .orderedAscending }
            SpotlightSettingsStore.save(spotlight, to: preferences)
        }
        if !move.agent.isEmpty {
            NotificationCenter.default.post(name: .excludedFoldersWillMove, object: vault.id)
        }
        saveExcludedFolders(of: move, moving: true) { folders in
            ExclusionMove.unique(folders + move.agent.map(\.new))
        }
        return move
    }

    /// The move is over. `moved`: it was done. When it was not, what is on the disk decides, and in doubt both paths
    /// stay excluded.
    func endExclusionMove(_ move: ExclusionMove, moved: Bool) {
        guard !move.isEmpty, let preferences else { return }
        saveExcludedFolders(of: move, moving: false) { folders in
            var result = folders
            for entry in move.agent {
                let stayed = !moved && isFolder(entry.old) && !isFolder(entry.new)
                let went = moved || (isFolder(entry.new) && !isFolder(entry.old))
                if went {
                    result = result.map { $0 == entry.old ? entry.new : $0 }
                } else if stayed, !move.agentBefore.contains(entry.new) {
                    result.removeAll { $0 == entry.new }
                }
            }
            return ExclusionMove.unique(result)
        }
        if !moved, !move.spotlightAdded.isEmpty {
            removeFromSpotlight(move.spotlightAdded.filter { !isFolder($0) }, preferences: preferences)
        }
        if !move.agent.isEmpty {
            let folders = storedAgentSettings(UserDefaultsAgentSettingsStore(defaults: preferences)).excludedFolders
            writeExcludedFoldersBlock(folders)
        }
    }

    /// Before the undo of a move rewrites `AGENTS.md`: the block is put back to what the move left, or the undo would
    /// take the file for edited.
    func prepareExclusionUndo(_ move: ExclusionMove, edited: [String]) {
        guard !move.agent.isEmpty, edited.contains(ExcludedFoldersBlock.fileName) else { return }
        writeExcludedFoldersBlock(move.agentBefore)
    }

    /// The move was taken back: what it added to the list of Spotlight goes away again.
    func forgetExclusions(addedBy move: ExclusionMove) {
        guard let preferences, !move.spotlightAdded.isEmpty else { return }
        removeFromSpotlight(move.spotlightAdded.filter { !isFolder($0) }, preferences: preferences)
    }

    private func writeExcludedFoldersBlock(_ folders: [String]) {
        let listed = AgentNoteAccess(vault: vault, excludedFolders: folders).excludedFolders
        // A file that cannot be written now is written by the agent panel at the next change.
        try? ExcludedFoldersBlock.sync(vault: vault, folders: listed)
    }

    private func removeFromSpotlight(_ folders: [String], preferences: UserDefaults) {
        SpotlightSettingsStore.update({ $0.excludedFolders.removeAll { folders.contains($0) } }, in: preferences)
    }

    private func isFolder(_ path: String) -> Bool {
        var isDirectory: ObjCBool = false
        let exists = FileManager.default.fileExists(
            atPath: vault.rootURL.appendingPathComponent(path).path, isDirectory: &isDirectory)
        return exists && isDirectory.boolValue
    }

    /// The settings that apply to the vault, as `AgentSettingsModel.settings(for:)` gives them.
    private func storedAgentSettings(_ store: UserDefaultsAgentSettingsStore) -> AgentSettings {
        store.loadOverride(for: vault.id) ?? (store.legacyVaultsMigrated() ? .forNewVault : store.load())
    }

    /// Changes the excluded folders in the settings of this vault only, and tells the copies.
    private func saveExcludedFolders(of move: ExclusionMove, moving: Bool, _ change: ([String]) -> [String]) {
        guard let preferences, !move.agent.isEmpty else { return }
        let store = UserDefaultsAgentSettingsStore(defaults: preferences)
        var own = storedAgentSettings(store)
        // No model gave the vault its own settings: the tokens of the remote agents are copied later.
        if store.loadOverride(for: vault.id) == nil, !own.remoteAgents.isEmpty {
            store.setPendingTokenCopies(own.remoteAgents.map(\.id), for: vault.id)
        }
        own.excludedFolders = change(own.excludedFolders)
        store.saveOverride(own, for: vault.id)
        NotificationCenter.default.post(name: .excludedFoldersDidMove, object: vault.id, userInfo: ["moving": moving])
    }
}

// MARK: - The copy of the settings

/// Observers that go away with their owner.
final class NotificationTokens: @unchecked Sendable {
    private let tokens: [any NSObjectProtocol]

    init(_ tokens: [any NSObjectProtocol]) { self.tokens = tokens }

    deinit { tokens.forEach(NotificationCenter.default.removeObserver) }
}

extension AgentSettingsModel {
    /// A move rewrites the excluded folders in the store (`VaultSession.beginExclusionMove`): the copy here is read
    /// again at once. Posted and received on the main thread.
    func observeExclusionMoves() -> NotificationTokens {
        let center = NotificationCenter.default
        let will = center.addObserver(forName: .excludedFoldersWillMove, object: nil, queue: nil) { [weak self] note in
            guard let vault = note.object as? UUID else { return }
            MainActor.assumeIsolated { self?.ensureOwnSettings(for: vault) }
        }
        let did = center.addObserver(forName: .excludedFoldersDidMove, object: nil, queue: nil) { [weak self] note in
            guard let vault = note.object as? UUID else { return }
            let moving = note.userInfo?["moving"] as? Bool == true
            MainActor.assumeIsolated { self?.reloadOverride(for: vault, moving: moving) }
        }
        return NotificationTokens([will, did])
    }

    private func reloadOverride(for vault: UUID, moving: Bool) {
        if moving { movingExclusions.insert(vault) } else { movingExclusions.remove(vault) }
        overrideCache[vault] = nil
        overrideRevision += 1
    }
}
