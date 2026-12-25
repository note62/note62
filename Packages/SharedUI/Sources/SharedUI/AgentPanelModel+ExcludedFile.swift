import AgentKit
import Foundation

extension AgentPanelModel {
    /// Keeps the block of excluded folders in `AGENTS.md` of the vault in line with the settings (docs/08, "Vyloučené
    /// složky"): at the start and whenever the folders change. The panel is the one place that sees every change of
    /// the settings, whether or not it is on screen. A file that cannot be written now is tried again at the next
    /// change.
    func syncExcludedFoldersFile() {
        // While a move rewrites the folders the block stays: the move checks the file it planned from, and writes the
        // block itself when it is over.
        guard !isShutDown, !settings.movingExclusions.contains(vault.id) else { return }
        let folders = AgentNoteAccess(vault: vault, excludedFolders: effective.excludedFolders).excludedFolders
        guard folders != syncedExcludedFolders else { return }
        do {
            try ExcludedFoldersBlock.sync(vault: vault, folders: folders)
            syncedExcludedFolders = folders
        } catch {
            syncedExcludedFolders = nil
        }
    }
}
