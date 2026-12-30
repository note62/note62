import Foundation
import VaultKit

/// Settings › Folders and Roles, "Templates" (docs/03, #1093): where the templates are and which one a new daily note
/// is made from. Both are kept in `.note62/settings.json` of the vault.
extension VaultSession {
    /// The folders that can hold the templates: every folder of the vault, the default and the one set now.
    public var templateFolderChoices: [String] {
        let usual = TemplatesFolder(VaultSettings.defaultTemplatesFolder, in: vault).path
        var found: Set<String> = [usual, settings.templatesFolder]
        func collect(_ items: [TreeItem]) {
            // A hidden folder cannot hold the templates: the settings refuse such a path.
            for item in items where item.isFolder && !item.name.hasPrefix(".") {
                found.insert(item.id)
                collect(item.children)
            }
        }
        collect(root.children)
        return found.filter { !$0.isEmpty }.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    /// The path of the daily template that is set, `""` for none (also when the setting names no template).
    public var dailyTemplatePath: String {
        settings.dailyTemplate.flatMap { resolveTemplate($0)?.path } ?? ""
    }

    /// Sets the templates folder; the daily template is kept when it is one of the templates of the new folder.
    public func setTemplatesFolder(_ folder: String) throws {
        try VaultSettings.saveTemplatesFolder(folder, to: vault)
        applySavedTemplateSettings()
    }

    /// Sets the template of the daily notes; `""` for none (a daily note gets a heading with the date).
    public func setDailyTemplate(_ path: String) throws {
        try VaultSettings.saveDailyTemplate(path.isEmpty ? nil : path, to: vault)
        applySavedTemplateSettings()
    }

    /// Takes the whole file over: another window or a move may have changed the other value meanwhile.
    private func applySavedTemplateSettings() {
        settingsSaves += 1
        applyFolderRoles(to: VaultSettings.load(from: vault))
    }
}
