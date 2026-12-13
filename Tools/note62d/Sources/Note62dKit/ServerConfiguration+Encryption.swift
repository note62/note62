import Foundation

extension ServerConfiguration {
    /// `[encryption]` and `NOTE62D_ENCRYPTION_KEY_FILE` (ADR 0008): the file with the vault key of the encrypted
    /// transport of the vault of the `[vault]` section. A vault of `[[vaults]]` has `encryption_key_file` of its own.
    /// Whether the transport is encrypted at all is decided by `note62d encryption init`, not by the configuration.
    static func applyEncryption(
        file: [String: TOMLValue], env: (String) -> String?, to result: inout ServerConfiguration
    ) throws {
        let section = try section("encryption", in: file)
        try reject(unknown: section, allowed: ["key_file", "required", "header_writes"], in: "[encryption]")
        let path = try env("ENCRYPTION_KEY_FILE") ?? string("key_file", in: section, "[encryption]")
        let required =
            try env("ENCRYPTION_REQUIRED").map { try boolean($0, "NOTE62D_ENCRYPTION_REQUIRED") }
            ?? bool("required", in: section, "[encryption]")
        let writes =
            try env("ENCRYPTION_HEADER_WRITES").map { try boolean($0, "NOTE62D_ENCRYPTION_HEADER_WRITES") }
            ?? bool("header_writes", in: section, "[encryption]")
        if path != nil || required != nil || writes != nil {
            guard let name = result.defaultVault, let index = result.vaults.firstIndex(where: { $0.name == name })
            else {
                throw ConfigurationError(
                    "[encryption] belongs to the vault of the [vault] section; a vault of [[vaults]] has "
                        + "encryption_key_file, encryption_required and encryption_header_writes.")
            }
            if let path { result.vaults[index].encryptionKeyFile = path }
            if let required { result.vaults[index].encryptionRequired = required }
            if let writes { result.vaults[index].encryptionHeaderWrites = writes }
        }
        try result.validateKeyFiles()
    }

    /// The key file must not lie inside a served vault: the MCP tools and WebDAV would hand the key out. Compared by
    /// the real place (symbolic links resolved; the part that does not exist yet is appended as it is).
    func validateKeyFiles() throws {
        for entry in vaults {
            guard let keyFile = entry.encryptionKeyFile, !keyFile.isEmpty else { continue }
            // A relative path would mean another file for every folder the command is started from.
            guard keyFile.hasPrefix("/") else {
                throw ConfigurationError(
                    "The key file of the vault '\(entry.name)' must be an absolute path (it is '\(keyFile)').")
            }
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
