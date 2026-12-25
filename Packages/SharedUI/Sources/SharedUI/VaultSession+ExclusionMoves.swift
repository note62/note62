import AgentKit
import Foundation
import VaultKit

// The folders excluded from the agent and from Spotlight are stored as paths (docs/08, "Soukromí"), so a rename or a
// move in the app has to take them along, or the notes under the new path become readable. Before the files move the
// new paths are excluded as well; after it the old ones are dropped from the list of the vault. The list of Spotlight
// is one for every vault: nothing is ever taken out of it, not even by an undo or a failed move (another vault may
// count on the same path).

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
    /// The list of the vault before the move.
    var agentBefore: [String] = []
    /// What the update of the block did to `AGENTS.md`, for the undo.
    var blockEdit: BlockEdit?
    /// Whether the list of Spotlight is touched at all.
    var spotlight = false
    /// Where the folder went is a guess: the old paths stay on the list of the vault too.
    var keepsOld = false

    struct BlockEdit: Sendable, Equatable {
        /// The file as the move left it.
        var rewritten: String
        /// The same with the block of the new paths.
        var synced: String
    }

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

    /// The list after the move. `moved`: it was done. When it was not, what is on the disk decides, and in doubt both
    /// paths stay. `stillCovers`: a folder that did not move is still left out by the old path (on a volume that tells
    /// case apart, `private` excludes `Private` too, and only one of them may have moved).
    static func settled(
        _ folders: [String], move: ExclusionMove, moved: Bool, isFolder: (String) -> Bool,
        stillCovers: (String) -> Bool
    ) -> [String] {
        var result = folders
        for entry in move.agent {
            let stayed = !moved && isFolder(entry.old) && !isFolder(entry.new)
            if moved || (isFolder(entry.new) && !isFolder(entry.old)) {
                let renamedOnlyCase = folded(entry.old) == folded(entry.new)
                if renamedOnlyCase || !stillCovers(entry.old) {
                    result = result.map { $0 == entry.old ? entry.new : $0 }
                }
            } else if stayed, !move.agentBefore.contains(entry.new) {
                result.removeAll { $0 == entry.new }
            }
        }
        return unique(result)
    }

    /// Whether a folder under `root` has this path, compared without regard to case or Unicode form. A directory that
    /// cannot be listed counts as having it.
    static func hasFolder(matching path: String, under root: URL) -> Bool {
        var found = [root]
        for part in VaultPath.components(path) {
            var next: [URL] = []
            for directory in found {
                guard
                    let items = try? FileManager.default.contentsOfDirectory(
                        at: directory, includingPropertiesForKeys: [.isDirectoryKey])
                else { return true }
                next += items.filter {
                    VaultPath.folded($0.lastPathComponent) == VaultPath.folded(part)
                        && (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
                }
            }
            if next.isEmpty { return false }
            found = next
        }
        return true
    }

    private static func folded(_ path: String) -> [String] {
        VaultPath.components(path).map(VaultPath.folded)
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
        let added = ExclusionMove.unique(shared.map(\.new)).filter { !spotlight.excludedFolders.contains($0) }
        guard !move.isEmpty else { return move }
        if !added.isEmpty {
            spotlight.excludedFolders += added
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

    /// The move is over (`moved`: it was done): the list of the vault and the block of `AGENTS.md` are settled. Called
    /// after the index has the rewritten notes, which it knows by their content.
    func endExclusionMove(_ move: inout ExclusionMove, moved: Bool) {
        guard !move.agent.isEmpty, let preferences else { return }
        let settling = move
        saveExcludedFolders(of: move, moving: false) { folders in
            ExclusionMove.settled(
                folders, move: settling, moved: moved, isFolder: isFolder,
                stillCovers: { settling.keepsOld || ExclusionMove.hasFolder(matching: $0, under: vault.rootURL) })
        }
        let folders = storedAgentSettings(UserDefaultsAgentSettingsStore(defaults: preferences)).excludedFolders
        move.blockEdit = writeExcludedFoldersBlock(folders)
    }

    /// Before the undo of a move rewrites `AGENTS.md`: the file is put back to what the move left, or the undo would
    /// take it for edited. A file changed since stays as it is.
    func prepareExclusionUndo(_ move: ExclusionMove, edited: [String]) {
        let file = ExcludedFoldersBlock.fileName
        guard let edit = move.blockEdit, edited.contains(file) else { return }
        _ = try? vault.writeNote(edit.rewritten, to: file, ifUnchangedFrom: edit.synced)
    }

    private func writeExcludedFoldersBlock(_ folders: [String]) -> ExclusionMove.BlockEdit? {
        let file = ExcludedFoldersBlock.fileName
        let listed = AgentNoteAccess(vault: vault, excludedFolders: folders).excludedFolders
        let rewritten = try? vault.readNote(at: file)
        // A file that cannot be written now is written by the agent panel at the next change.
        try? ExcludedFoldersBlock.sync(vault: vault, folders: listed)
        guard let rewritten, let synced = try? vault.readNote(at: file), synced != rewritten else { return nil }
        return ExclusionMove.BlockEdit(rewritten: rewritten, synced: synced)
    }

    private func isFolder(_ path: String) -> Bool {
        var isDirectory: ObjCBool = false
        let exists = FileManager.default.fileExists(
            atPath: vault.rootURL.appendingPathComponent(path).path, isDirectory: &isDirectory)
        return exists && isDirectory.boolValue
    }

    /// The settings that apply to the vault, as `AgentSettingsModel.settings(for:)` gives them.
    func storedAgentSettings(_ store: UserDefaultsAgentSettingsStore) -> AgentSettings {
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
