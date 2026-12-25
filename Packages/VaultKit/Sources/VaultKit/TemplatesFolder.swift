import Foundation

/// The folder of the templates (docs/03). Everything that asks whether a note is a template asks this type, so the
/// overviews, the views and the list of templates cannot differ.
public struct TemplatesFolder: Sendable {
    /// The folder as the vault spells it: a volume that ignores letter case takes `templates` in the settings for the
    /// folder `Templates`. A folder that does not exist keeps the spelling of the setting.
    public let path: String

    public init(_ setting: String, in vault: Vault) {
        var url = vault.rootURL
        var spelled: [String] = []
        for component in VaultPath.components(setting) {
            let entries = (try? FileManager.default.contentsOfDirectory(atPath: url.path)) ?? []
            var name = component
            let key = VaultPath.normalized(component)
            let listed = entries.contains { VaultPath.normalized($0) == key }
            // Found under this spelling but not listed with it: the volume ignores letter case.
            if !listed, FileKind.of(path: url.appendingPathComponent(component).path) != .missing {
                let folded = VaultPath.folded(component)
                name = entries.first { VaultPath.folded($0) == folded } ?? component
            }
            spelled.append(VaultPath.normalized(name))
            url.appendPathComponent(name)
        }
        path = spelled.joined(separator: "/")
    }

    /// Whether the note at `notePath` lies in the folder or below it. Letter case counts, as it does for the other
    /// folders of the vault.
    public func contains(_ notePath: String) -> Bool { VaultPath.isDescendant(notePath, of: path) }
}
