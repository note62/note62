import Foundation
import VaultKit

/// Settings › Folders and Roles, "Templates" (docs/03, #1093): where the templates are and which one a new daily note
/// is made from. Both are kept in `.note62/settings.json` of the vault.
extension VaultSession {
    /// The folders that can hold the templates: every folder of the vault, the default and the one set now.
    public var templateFolderChoices: [String] {
        var found: Set<String> = [VaultSettings.defaultTemplatesFolder, settings.templatesFolder]
        func collect(_ items: [TreeItem]) {
            for item in items where item.isFolder {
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
        try saveTemplateSettings(folder: folder, dailyTemplate: loadedSettings.dailyTemplate)
    }

    /// Sets the template of the daily notes; `""` for none (a daily note gets a heading with the date).
    public func setDailyTemplate(_ path: String) throws {
        try saveTemplateSettings(folder: settings.templatesFolder, dailyTemplate: path.isEmpty ? nil : path)
    }

    private func saveTemplateSettings(folder: String, dailyTemplate: String?) throws {
        try VaultSettings.saveTemplates(folder: folder, dailyTemplate: dailyTemplate, to: vault)
        applyFolderRoles(to: VaultSettings.load(from: vault))
    }
}
