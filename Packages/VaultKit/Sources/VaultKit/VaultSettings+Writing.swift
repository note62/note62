import Foundation

extension VaultSettings {
    /// Writes the templates folder into `settings.json` (docs/03, #1093). The other keys of the file stay, also the
    /// daily template; the default is taken out. A file that is not a JSON object is not overwritten, neither is one
    /// that is not downloaded. It waits for a move of a folder that is just changing the same file
    /// (``Vault/move(from:to:)``) and keeps what the move wrote.
    public static func saveTemplatesFolder(_ folder: String, to vault: Vault) throws {
        try vault.serializingFolderRoles(requireLock: false) { _ in
            try write(to: vault) { setTemplatesFolder(folder, in: &$0) }
        }
    }

    /// Writes the template of the daily notes, `nil` for none, like ``saveTemplatesFolder(_:to:)``.
    public static func saveDailyTemplate(_ template: String?, to vault: Vault) throws {
        try vault.serializingFolderRoles(requireLock: false) { _ in
            try write(to: vault) { $0["dailyTemplate"] = template }
        }
    }

    fileprivate static func setTemplatesFolder(_ folder: String, in object: inout [String: Any]) {
        object["templatesFolder"] = folder == defaultTemplatesFolder ? nil : folder
    }

    /// Reads the file, changes its keys and writes it (the caller holds the lock).
    fileprivate static func write(to vault: Vault, change: (inout [String: Any]) -> Void) throws {
        let components = [Vault.metadataFolderName, "settings.json"]
        let path = components.joined(separator: "/")
        let url = vault.rootURL.appendingPathComponent(path)
        var object: [String: Any] = [:]
        do {
            let data = try vault.readFileData(components: components, path: path)
            guard let read = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                throw CocoaError(.fileReadCorruptFile)
            }
            object = read
        } catch VaultError.notFound {
            // No settings yet. An evicted file is `notDownloaded`, not missing.
        }
        change(&object)
        let data = try JSONSerialization.data(
            withJSONObject: object, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        let directory = try vault.openDirectory([Vault.metadataFolderName], create: true, path: url.path)
        defer { close(directory) }
        try AtomicFile.write(data + Data("\n".utf8), inDirectory: directory, name: "settings.json", path: url.path)
    }

    /// The settings after the folder `source` moved to `destination`: the templates folder and the path of the daily
    /// template follow when they are in it (#1541). A template that is named without a folder stays, it is looked for
    /// in the templates folder. A place the settings cannot name (a hidden folder) is not followed.
    func following(from source: String, to destination: String) -> VaultSettings {
        func moved(_ path: String) -> String? {
            guard VaultPath.isDescendant(path, of: source) else { return nil }
            let rest = VaultPath.components(path).dropFirst(VaultPath.components(source).count)
            let target = (VaultPath.components(destination) + rest).joined(separator: "/")
            return Self.safeFolder(target) == target ? target : nil
        }
        var result = self
        result.templatesFolder = moved(templatesFolder) ?? templatesFolder
        if let dailyTemplate, VaultPath.components(dailyTemplate).count > VaultPath.components(source).count {
            result.dailyTemplate = moved(dailyTemplate) ?? dailyTemplate
        }
        return result
    }
}

extension Vault {
    /// What `settings.json` says about the templates before the item at `source` moves, spelled as the directory has
    /// it: a volume that ignores letter case takes `templates` for the folder `Templates`, which cannot be told after
    /// the move. `nil` when no folder moves or the file cannot be read now.
    func templateSettings(beforeMoving source: String) -> VaultSettings? {
        guard FileKind.of(path: rootURL.path + "/" + source) == .directory,
            var settings = VaultSettings.loadIfAvailable(from: self)
        else { return nil }
        settings.templatesFolder = TemplatesFolder(settings.templatesFolder, in: self).path
        settings.dailyTemplate = settings.dailyTemplate.map { $0.contains("/") ? actualSpelling(of: $0) : $0 }
        return settings
    }

    /// Called under the lock of the roles after a folder moved. The move has happened, so a file that cannot be written
    /// is no error of it.
    func followTemplates(_ before: VaultSettings?, from source: String, to destination: String) {
        guard let before else { return }
        let after = before.following(from: source, to: destination)
        guard after != before else { return }
        try? VaultSettings.write(to: self) {
            VaultSettings.setTemplatesFolder(after.templatesFolder, in: &$0)
            $0["dailyTemplate"] = after.dailyTemplate
        }
    }
}
