import AgentKit
import Foundation
import VaultKit

// Excluded folders renamed or moved outside the app (#1268, docs/08): the memory of the vault says which folder each
// path meant, and the lists follow it before the index and the agent see the new state.

extension VaultSession {
    static func excludedFolderMemory(for vault: Vault, index: IndexLocation) -> ExcludedFolderMemory? {
        let folder: URL
        switch index {
        case .none: return nil
        case .directory(let url): folder = url
        case .standard:
            guard let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            else { return nil }
            folder = VaultSupportFolder.root(applicationSupport: base, vaultID: vault.id)
        }
        return .attach(root: vault.rootURL, file: folder.appendingPathComponent("excluded-folders.json"))
    }

    /// Follows the excluded folders that are elsewhere now. `batch`: what the watcher reports (`nil`: the vault was
    /// just opened).
    func reconcileExcludedFolders(_ batch: [VaultChange]?) {
        // A move in the app takes its folders along itself.
        guard let excludedMemory, let preferences, pathsInRefactor.isEmpty else { return }
        let store = UserDefaultsAgentSettingsStore(defaults: preferences)
        let listed =
            storedAgentSettings(store).excludedFolders + SpotlightSettingsStore.load(preferences).excludedFolders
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
        for move in excludedMemory.reconcile(listed: listed, changed: changed, foldersChanged: folders) {
            let paths = [(from: move.from, to: move.to)]
            var exclusions = beginExclusionMove(paths)
            exclusions.keepsOld = move.guessed
            endExclusionMove(&exclusions, moved: true)
            excludedMemory.moved(paths)
        }
    }
}
