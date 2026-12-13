import Foundation

extension ServerConfiguration {
    /// `[encryption]` and `NOTE62D_ENCRYPTION_KEY_FILE` (ADR 0008): the file with the vault key of the encrypted
    /// transport of the vault of the `[vault]` section. A vault of `[[vaults]]` has `encryption_key_file` of its own.
    /// Whether the transport is encrypted at all is decided by `note62d encryption init`, not by the configuration.
    static func applyEncryption(
        file: [String: TOMLValue], env: (String) -> String?, to result: inout ServerConfiguration
    ) throws {
        let section = try section("encryption", in: file)
        try reject(unknown: section, allowed: ["key_file"], in: "[encryption]")
        if let path = try env("ENCRYPTION_KEY_FILE") ?? string("key_file", in: section, "[encryption]") {
            guard let name = result.defaultVault, let index = result.vaults.firstIndex(where: { $0.name == name })
            else {
                throw ConfigurationError(
                    "[encryption] key_file belongs to the vault of the [vault] section; "
                        + "a vault of [[vaults]] has encryption_key_file.")
            }
            result.vaults[index].encryptionKeyFile = path
        }
        try result.validateKeyFilesOutsideVaults()
    }

    /// The key file must not lie inside a served vault: the MCP tools and WebDAV would hand the key out. Compared by
    /// the real place (symbolic links resolved; the part that does not exist yet is appended as it is).
    func validateKeyFilesOutsideVaults() throws {
        for entry in vaults {
            guard let keyFile = entry.encryptionKeyFile, !keyFile.isEmpty else { continue }
            let place = NoteServer.canonicalComponents(URL(fileURLWithPath: keyFile))
            for vault in vaults
            where place.starts(with: NoteServer.canonicalComponents(URL(fileURLWithPath: vault.path))) {
                throw ConfigurationError(
                    "The key file of the vault '\(entry.name)' (\(keyFile)) lies inside the vault '\(vault.name)', "
                        + "where the MCP tools and the sync clients could read the vault key. "
                        + "Set the key file to a file outside of every vault.")
            }
        }
    }
}
