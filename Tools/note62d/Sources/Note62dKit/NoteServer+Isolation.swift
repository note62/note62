import Foundation
import IndexKit
import VaultKit

/// Opening the vaults and the checks that keep them apart (docs/13, "Více vaultů").
extension NoteServer {
    /// Opens the vaults of a configuration after the checks that keep them apart (no vault inside another, no shared
    /// index or state folder, no state folder inside a vault or an index). `note62d restore` runs the same checks.
    ///
    /// A vault whose ignore rules are not known (`settings.json` cannot be read or is damaged) is not opened and is
    /// listed in `refused` with the reason; the others are served (#1321).
    static func openVaults(
        _ configuration: ServerConfiguration
    ) throws -> (opened: [OpenedVault], refused: [RefusedVault]) {
        try Self.checkIsolation(
            configuration.vaults.map {
                VaultPlace(
                    name: $0.name, root: URL(fileURLWithPath: $0.path, isDirectory: true),
                    index: $0.indexDirectory.map { URL(fileURLWithPath: $0, isDirectory: true) })
            })
        var opened: [OpenedVault] = []
        var refused: [RefusedVault] = []
        for entry in configuration.vaults {
            let root = URL(fileURLWithPath: entry.path, isDirectory: true)
            let vault: Vault
            do {
                vault = try Vault.open(at: root)
            } catch let error as VaultError {
                guard let reason = error.settingsRefusal else { throw error }
                // Its index and history stay protected from the other vaults. Where they are by default follows from
                // the vault ID: `vault.json` is read on its own, as the vault cannot be opened (the settings may be
                // only a placeholder).
                let manifest = root.appendingPathComponent(".note62/vault.json")
                let id = (try? Data(contentsOf: manifest))
                    .flatMap { try? JSONDecoder().decode(VaultManifest.self, from: $0) }?.vaultID
                let shared = configuration.vaults.count > 1
                let index =
                    try entry.indexDirectory.map { URL(fileURLWithPath: $0, isDirectory: true) }
                    ?? id.map { try Self.defaultIndexDirectory(vaultID: $0, name: entry.name, shared: shared) }
                let state =
                    index.map { Self.stateDirectory(for: entry, index: $0, shared: shared) }
                    ?? entry.stateDirectory.map { URL(fileURLWithPath: $0, isDirectory: true) }
                refused.append(RefusedVault(name: entry.name, root: root, index: index, state: state, reason: reason))
                continue
            }
            let directory =
                try entry.indexDirectory.map { URL(fileURLWithPath: $0, isDirectory: true) }
                ?? Self.defaultIndexDirectory(
                    vaultID: vault.id, name: entry.name, shared: configuration.vaults.count > 1)
            opened.append(
                OpenedVault(
                    configuration: entry, vault: vault, index: directory,
                    state: try Self.stateDirectory(for: entry, vault: vault, shared: configuration.vaults.count > 1)))
        }
        try Self.checkIsolation(
            opened.map {
                VaultPlace(name: $0.configuration.name, root: $0.vault.rootURL, index: $0.index, state: $0.state)
            } + refused.map { VaultPlace(name: $0.name, root: $0.root, index: $0.index, state: $0.state) })
        return (opened, refused)
    }

    /// One opened vault for a command of the command line (`history`, `restore`, `encryption`): the vault called
    /// `name`, or the only one. The same checks as at the start of the server.
    static func openedVault(_ configuration: ServerConfiguration, named name: String?) throws -> OpenedVault {
        let (opened, refused) = try openVaults(configuration)
        let wanted = name ?? (configuration.vaults.count == 1 ? configuration.vaults[0].name : nil)
        if let match = refused.first(where: { $0.name == wanted }) {
            throw ConfigurationError("Vault '\(match.name)': \(match.reason).")
        }
        if let name {
            guard let match = opened.first(where: { $0.configuration.name == name }) else {
                throw ConfigurationError("There is no vault named '\(name)'.")
            }
            return match
        }
        guard configuration.vaults.count == 1 else {
            throw ConfigurationError("The configuration has several vaults: say which one with --vault <name>.")
        }
        return opened[0]
    }

    /// Where the index of a vault lives when the configuration does not say. The folder of the vault's own id is used
    /// as before (`Application Support/Note62/<vaultID>/`), but with several vaults the name is part of the folder
    /// too: a copy of a vault has the same id, and two vaults must never share an index.
    static func defaultIndexDirectory(vaultID: UUID, name: String, shared: Bool, base: URL? = nil) throws -> URL {
        let single =
            try base.map { $0.appendingPathComponent(vaultID.uuidString).appendingPathComponent("index") }
            ?? VaultIndex.defaultDirectory(for: vaultID)
        return shared ? single.deletingLastPathComponent().appendingPathComponent("index-" + name) : single
    }

    /// Where the version history and the audit log of a vault live (see ``VaultState``).
    static func stateDirectory(for entry: VaultConfiguration, vault: Vault, shared: Bool) throws -> URL {
        let index =
            try entry.indexDirectory.map { URL(fileURLWithPath: $0, isDirectory: true) }
            ?? defaultIndexDirectory(vaultID: vault.id, name: entry.name, shared: shared)
        return stateDirectory(for: entry, index: index, shared: shared)
    }

    private static func stateDirectory(for entry: VaultConfiguration, index: URL, shared: Bool) -> URL {
        VaultState.defaultDirectory(
            configured: entry.stateDirectory, index: index, indexIsDefault: entry.indexDirectory == nil,
            name: entry.name, shared: shared)
    }

    struct OpenedVault {
        var configuration: VaultConfiguration
        var vault: Vault
        var index: URL
        var state: URL
    }

    /// A configured vault that is not served, see ``openVaults(_:)``.
    struct RefusedVault {
        var name: String
        var root: URL
        var index: URL?
        var state: URL?
        var reason: String
    }

    struct VaultPlace {
        var name: String
        var root: URL
        /// Where the index lives, when that is known.
        var index: URL?
        /// Where the history and the audit log live, when that is known.
        var state: URL?
    }

    /// The components of a path with its symbolic links resolved: the nearest folder that exists is resolved with
    /// `realpath`, the rest (not created yet) is appended. On macOS the file systems ignore case and normalization,
    /// so the names are compared in that spelling-free form.
    static func canonicalComponents(_ url: URL) -> [String] {
        // Walked from the root: every component that exists is resolved (links included) before the next one is
        // looked at, so `link/..` goes to the parent of what the link points to, not to the parent of the link.
        var resolved = URL(fileURLWithPath: "/")
        for part in url.path.split(separator: "/", omittingEmptySubsequences: true).map(String.init) {
            if part == "." { continue }
            if part == ".." {
                resolved.deleteLastPathComponent()
                continue
            }
            let next = resolved.appendingPathComponent(part)
            resolved = FileManager.default.fileExists(atPath: next.path) ? next.resolvingSymlinksInPath() : next
        }
        let parts = resolved.pathComponents
        #if canImport(Darwin)
        return parts.map(DAVStore.key)
        #else
        return parts
        #endif
    }

    /// Refuses vaults inside one another, two vaults with the same index folder and an index folder inside the root of
    /// another vault (the other vault would index and serve it).
    static func checkIsolation(_ vaults: [VaultPlace]) throws {
        let roots = vaults.map { canonicalComponents($0.root) }
        let indexes = vaults.map { $0.index.map(canonicalComponents) }
        let states = vaults.map { $0.state.map(canonicalComponents) }
        // The audit log and the history must be out of reach of every client of every vault (WebDAV and the MCP tools
        // see everything inside a vault), and two vaults must not share them.
        for (number, state) in states.enumerated() {
            guard let state else { continue }
            for (other, root) in roots.enumerated() where state.starts(with: root) {
                throw ConfigurationError(
                    "The state folder (history and audit log) of the vault '\(vaults[number].name)' lies inside the "
                        + "vault '\(vaults[other].name)'. Set state_dir to a folder outside of every vault.")
            }
            // The index is a cache that can be deleted and rebuilt at any time; the history and the audit log are not.
            for (other, index) in indexes.enumerated() {
                guard let index, state.starts(with: index) else { continue }
                throw ConfigurationError(
                    "The state folder (history and audit log) of the vault '\(vaults[number].name)' is the index "
                        + "folder of '\(vaults[other].name)' or lies inside it, and the index can be deleted and "
                        + "rebuilt. Set state_dir to a folder of its own.")
            }
            for other in states.indices where other > number {
                if let theirs = states[other], theirs == state {
                    throw ConfigurationError(
                        "The vaults '\(vaults[number].name)' and '\(vaults[other].name)' would share one state "
                            + "folder; set a different state_dir for each.")
                }
            }
        }
        for first in vaults.indices {
            for second in vaults.indices where second > first {
                let a = roots[first]
                let b = roots[second]
                if a.starts(with: b) || b.starts(with: a) {
                    throw ConfigurationError(
                        "The vaults '\(vaults[first].name)' and '\(vaults[second].name)' are one inside the other "
                            + "(or the same folder).")
                }
                if let x = indexes[first], let y = indexes[second], x == y {
                    throw ConfigurationError(
                        "The vaults '\(vaults[first].name)' and '\(vaults[second].name)' would share one index "
                            + "folder; set a different index_dir for each.")
                }
            }
            for other in vaults.indices where other != first {
                if let index = indexes[other], index.starts(with: roots[first]) {
                    throw ConfigurationError(
                        "The index of the vault '\(vaults[other].name)' lies inside the vault '\(vaults[first].name)'.")
                }
            }
        }
    }
}
