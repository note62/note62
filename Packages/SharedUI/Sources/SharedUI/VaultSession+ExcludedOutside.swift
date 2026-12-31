import AgentKit
import Foundation
import VaultKit

// Excluded folders renamed or moved outside the app (#1268, docs/08): the memory of the vault says which folder each
// path meant, and the lists follow it before the index and the agent see the new state.

extension IndexLocation {
    /// The folder given for the index of a vault; `nil` for the one of the app and for no index.
    func folder(for vaultID: UUID) -> URL? {
        switch self {
        case .none, .standard: nil
        case .directory(let url): url
        case .directories(let url): url.appendingPathComponent(vaultID.uuidString.lowercased(), isDirectory: true)
        }
    }
}

extension VaultSession {
    static func excludedFolderMemory(for vault: Vault, index: IndexLocation) -> ExcludedFolderMemory? {
        let folder: URL
        switch index {
        case .none: return nil
        case .directory, .directories:
            guard let own = index.folder(for: vault.id) else { return nil }
            folder = own
        case .standard:
            guard let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            else { return nil }
            folder = VaultSupportFolder.root(applicationSupport: base, vaultID: vault.id)
        }
        return .attach(vault: vault, file: folder.appendingPathComponent("excluded-folders.json"))
    }

    /// Follows the excluded folders that are elsewhere now. `batch`: what the watcher reports (`nil`: the vault was
    /// just opened). The disk is read off the main thread.
    func reconcileExcludedFolders(_ batch: [VaultChange]?) async {
        guard let excludedMemory, let listed = listedExcludedFolders() else { return }
        var changed: [String]? = []
        var folders = batch == nil
        for change in batch ?? [] {
            switch change {
            case .changed(let path): changed?.append(path)
            case .subtreeChanged(let path):
                changed?.append(path)
                folders = true
            default: changed = nil
            }
        }
        if batch == nil || changed == nil { (changed, folders) = (nil, true) }
        let (paths, all) = (changed, folders)
        let moves = await OffMain.job {
            excludedMemory.reconcile(listed: listed, changed: paths, foldersChanged: all)
        }.value
        guard !isStopped else { return }
        // What a move in the app is moving right now it takes along itself.
        follow(moves.filter { move in !pathsInRefactor.contains { related($0, move.from) } })
    }

    /// Puts the lists in line with folders that are elsewhere now. Every new path is added before an old one is
    /// dropped: two folders may have gone from the same listed path (they differ in case only).
    func follow(_ moves: [ExcludedFolderMemory.Move]) {
        var begun = moves.map { move in
            var exclusions = beginExclusionMove([(from: move.from, to: move.to)])
            exclusions.keepsOld = move.guessed
            return exclusions
        }
        for index in begun.indices { endExclusionMove(&begun[index], moved: true) }
        excludedMemory?.moved(moves.map { (from: $0.from, to: $0.to) })
        // A folder that stayed listed under an old name (a new one is there) is remembered as itself.
        rememberExcludedFolders()
    }

    /// A folder was put on a list: which folder it is is remembered at once, so that a rename that comes before any
    /// change of the vault is followed too.
    func observeExcludedFolderSaves() -> NotificationTokens {
        let token = NotificationCenter.default.addObserver(
            forName: .excludedFoldersSaved, object: nil, queue: nil
        ) { [weak self] _ in
            if Thread.isMainThread {
                MainActor.assumeIsolated { self?.rememberExcludedFolders() }
            } else {
                Task { @MainActor in self?.rememberExcludedFolders() }
            }
        }
        return NotificationTokens([token])
    }

    private func rememberExcludedFolders() {
        guard let listed = listedExcludedFolders() else { return }
        excludedMemory?.remember(listed)
    }

    private func listedExcludedFolders() -> [String]? {
        guard let preferences else { return nil }
        let store = UserDefaultsAgentSettingsStore(defaults: preferences)
        return storedAgentSettings(store).excludedFolders
            + SpotlightSettingsStore.load(preferences).excludedFolders
    }

    private func related(_ first: String, _ second: String) -> Bool {
        VaultPath.isDescendant(first, of: second) || VaultPath.isDescendant(second, of: first)
    }
}

extension Notification.Name {
    /// A list of excluded folders was stored.
    static let excludedFoldersSaved = Notification.Name("note62.excludedFoldersSaved")
}
