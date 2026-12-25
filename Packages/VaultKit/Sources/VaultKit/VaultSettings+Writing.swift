import Foundation

extension VaultSettings {
    /// ``load(from:)`` that tells apart a file that cannot be read without waiting for a cloud provider (it is not
    /// downloaded): `nil` then, so that what was read last can stay.
    public static func loadIfAvailable(from vault: Vault) -> VaultSettings? {
        let components = [Vault.metadataFolderName, "settings.json"]
        do {
            let data = try vault.readFileData(components: components, path: components.joined(separator: "/"))
            return data.count <= 1_000_000 ? VaultSettings(json: data) : VaultSettings()
        } catch VaultError.notDownloaded {
            return nil
        } catch {
            return VaultSettings()
        }
    }

    /// Writes the templates folder and the daily template into `settings.json` (docs/03, #1093). The other keys of
    /// the file stay; a value that is the default is taken out. A file that is not a JSON object is not overwritten,
    /// neither is one that is not downloaded.
    public static func saveTemplates(folder: String, dailyTemplate: String?, to vault: Vault) throws {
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
        object["templatesFolder"] = folder == defaultTemplatesFolder ? nil : folder
        object["dailyTemplate"] = dailyTemplate
        let data = try JSONSerialization.data(
            withJSONObject: object, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        let directory = try vault.openDirectory([Vault.metadataFolderName], create: true, path: url.path)
        defer { close(directory) }
        try AtomicFile.write(data + Data("\n".utf8), inDirectory: directory, name: "settings.json", path: url.path)
    }
}
