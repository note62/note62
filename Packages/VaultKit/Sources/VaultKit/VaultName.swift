import Foundation

extension Vault {
    /// Gives the vault in `folder` another name in its manifest, for a folder that gets its name after the vault was
    /// made (#1214). The unknown keys of the manifest stay.
    public static func rename(manifestIn folder: URL, to name: String) throws {
        let url = folder.appendingPathComponent(metadataFolderName, isDirectory: true)
            .appendingPathComponent("vault.json")
        var (manifest, data) = try readManifestAndBytesOnce(at: url)
        manifest.name = name
        let updated = try encodeManifest(manifest, keepingUnknownKeysOf: data)
        do {
            try updated.write(to: url, options: .atomic)
        } catch {
            throw VaultError.io(url.path, error)
        }
    }
}
