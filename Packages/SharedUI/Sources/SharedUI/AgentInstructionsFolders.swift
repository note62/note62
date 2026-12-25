import AgentKit
import Foundation
import VaultKit

extension AgentInstructionsFile.Folders {
    /// The folders the default `AGENTS.md` names for `vault`: the daily notes (not when the vault does not use
    /// them), the templates and the inbox, as the settings and the roles of the folders of the vault say.
    public init(vault: Vault) {
        let settings = vault.resolvingFolderRoles(VaultSettings.load(from: vault))
        let daily = vault.folderRoles.isUnused(.journal) || settings.dailyFolder.isEmpty ? nil : settings.dailyFolder
        let inbox = vault.folder(for: .inbox).flatMap { $0.isEmpty ? nil : $0 }
        let templates = TemplatesFolder(settings.templatesFolder, in: vault).path
        self.init(daily: daily, templates: templates, inbox: inbox)
    }
}
